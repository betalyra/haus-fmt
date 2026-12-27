import Haus.Packages.Done

/-!
# What a build counts together (§13.3, "Files and limits")

A build counts each text before it reads it and each directory when it lists
it, once (`count`), and ends at the first that goes over a limit of all of
them together (`St.refused`).

- **The limits hold** (`texts_le`, `entries_le`): whatever the outcome, the
  texts read have at most `Limits.texts` bytes together, and the directories
  listed at most `Limits.dirEntries` entries.
- **What is counted doesn't depend on the order** (a step of R3): `foot V T` is
  what loading the target `T` counts, a property of the tree alone. In every
  state of a run, what is counted is that of what came before `load` and of
  the targets started; and a target finished has all of its own counted
  (`Cnt`, `load_cnt`). So a run that starts only targets a successful run
  finished counts nothing which that run didn't, and stays within the limits
  too (`CntE.not_refused`), which `Haus.Packages.Walk` needs.
-/

namespace Haus.Packages

/-! ## Sums -/

theorem sum_le_of_subset {α : Type} [DecidableEq α] (f : α → Nat) : ∀ {l l' : List α}, l.Nodup → (∀ x ∈ l, x ∈ l') → (l.map f).sum ≤ (l'.map f).sum
  | [], _, _, _ => Nat.zero_le _
  | a :: l, l', hn, h => by
    obtain ⟨ha, hn⟩ := List.nodup_cons.mp hn
    have hp := List.perm_cons_erase (h a List.mem_cons_self)
    rw [(hp.map f).sum_nat, List.map_cons, List.map_cons, List.sum_cons, List.sum_cons]
    refine Nat.add_le_add_left (sum_le_of_subset f hn fun x hx => ?_) _
    exact (List.mem_erase_of_ne (by rintro rfl; exact ha hx)).mpr (h x (List.mem_cons_of_mem _ hx))

/-- The bytes of a text and the entries of a directory, as they count: none for what is built in. -/
def Counted.weight (t : Tree) (c : Config) : Counted → Nat
  | .text p => if c.builtIn p.dropLast then 0 else match t.at? p with | some (.file bs) => bs.length | _ => 0
  | .dir d => if c.builtIn d then 0 else (t.list d).length

/-- What is counted, without the numbers. -/
abbrev St.items (s : St) : List Counted := s.counted.map (·.1)

/-- Each thing is counted once, with its own number, and all together are within the limits. -/
structure Sums (env : Env) (s : St) : Prop where
  nodup : s.items.Nodup
  weight : ∀ x ∈ s.counted, x.2 = x.1.weight env.tree env.config
  within : ∀ i, together s.counted i ≤ i.limit env.config.limits
  /-- What is refused wasn't counted, and would go over its limit. -/
  over : ∀ i n, s.refused = some (i, n) → i ∉ s.items ∧ n = i.weight env.tree env.config ∧ i.limit env.config.limits < together s.counted i + n

theorem Counted.with_self (i : Counted) : i.with i = true := by cases i <;> rfl

theorem Counted.with_limit {i j : Counted} (h : i.with j = true) (l : Limits) : i.limit l = j.limit l := by
  cases i <;> cases j <;> first | rfl | cases h

theorem Counted.with_together {i j : Counted} (h : i.with j = true) (l : List (Counted × Nat)) : together l i = together l j := by
  have : (fun x : Counted × Nat => i.with x.1) = fun x => j.with x.1 := by
    funext ⟨k, _⟩
    cases i <;> cases j <;> cases k <;> first | rfl | cases h
  unfold together
  rw [this]

theorem together_cons (x : Counted × Nat) (l : List (Counted × Nat)) (i : Counted) :
    together (x :: l) i = (if i.with x.1 then x.2 else 0) + together l i := by
  unfold together
  rw [List.filter_cons]
  split <;> simp

/-- What is counted in one state and one thing more, all of it counted in another state: it isn't more there. -/
theorem together_le {t : Tree} {c : Config} {l l' : List (Counted × Nat)} {i : Counted} (hn : (l.map (·.1)).Nodup)
    (hw : ∀ x ∈ l, x.2 = x.1.weight t c) (hw' : ∀ x ∈ l', x.2 = x.1.weight t c) (hi : i ∉ l.map (·.1))
    (h : ∀ j ∈ l.map (·.1), j ∈ l'.map (·.1)) (hi' : i ∈ l'.map (·.1)) : together l i + i.weight t c ≤ together l' i := by
  have pair : ∀ j ∈ l'.map (·.1), (j, j.weight t c) ∈ l' := by
    intro j hj
    obtain ⟨⟨k, n⟩, hx, rfl⟩ := List.mem_map.mp hj
    have := hw' _ hx
    simp only at this
    rwa [← this]
  have hn' : ((i, i.weight t c) :: l).Nodup := by
    refine List.nodup_cons.mpr ⟨fun hm => hi (List.mem_map.mpr ⟨_, hm, rfl⟩), ?_⟩
    exact (List.pairwise_map.mp hn).imp fun hne he => hne (by rw [he])
  have key : together ((i, i.weight t c) :: l) i ≤ together l' i := by
    unfold together
    refine sum_le_of_subset _ (hn'.filter _) fun x hx => ?_
    obtain ⟨hx, hk⟩ := List.mem_filter.mp hx
    refine List.mem_filter.mpr ⟨?_, hk⟩
    rcases List.mem_cons.mp hx with rfl | hx
    · exact pair _ hi'
    · have := pair _ (h _ (List.mem_map.mpr ⟨x, hx, rfl⟩))
      rwa [← hw _ hx] at this
  rw [together_cons, Counted.with_self] at key
  simp only [↓reduceIte] at key
  omega

/-! ## What a step counts -/

/-- What was read of a package is counted. -/
structure Cached (s : St) : Prop where
  manifests : ∀ d m, (d, m) ∈ s.manifests → .dir d ∈ s.items ∧ .text (d ++ ["package.haus"]) ∈ s.items
  npm : ∀ p r, (p, r) ∈ s.npm → .dir p.dropLast ∈ s.items ∧ .text p ∈ s.items

/-- A state of a build that goes on. -/
structure Going (env : Env) (s : St) : Prop where
  cached : Cached s
  sums : Sums env s
  refused : s.refused = none

/--
What a step that counts `F` leaves of the state `s`: what was counted and
nothing but `F` added, all of `F` unless it fails; what it refuses is of `F`.
-/
structure After (env : Env) (F : Counted → Prop) (s : St) (ok : Prop) (s' : St) : Prop where
  cached : Cached s'
  sums : Sums env s'
  grows : ∀ i ∈ s.items, i ∈ s'.items
  only : ∀ i ∈ s'.items, i ∈ s.items ∨ F i
  refused : ∀ i n, s'.refused = some (i, n) → F i
  done : ok → s'.refused = none ∧ ∀ i, F i → i ∈ s'.items

/-- From the state `s`, `x` counts `F`. -/
def Counts {α} (env : Env) (x : M α) (F : Counted → Prop) (s : St) : Prop :=
  Going env s → After env F s (∃ a, (go x env s).1 = .ok a) (go x env s).2

theorem After.refl {env : Env} {s : St} (h : Going env s) {ok : Prop} : After env (fun _ => False) s ok s :=
  ⟨h.cached, h.sums, fun _ h => h, fun _ h => Or.inl h, fun i n hr => by rw [h.refused] at hr; (cases hr), fun _ => ⟨h.refused, fun _ h => h.elim⟩⟩

theorem After.congr {env : Env} {F G : Counted → Prop} {s s' : St} {ok : Prop} (h : After env F s ok s') (hFG : ∀ i, F i → G i)
    (hGF : ok → ∀ i, G i → F i ∨ i ∈ s'.items) : After env G s ok s' :=
  ⟨h.cached, h.sums, h.grows, fun i hi => (h.only i hi).imp id (hFG i), fun i n hr => hFG i (h.refused i n hr),
    fun ho => ⟨(h.done ho).1, fun i hi => (hGF ho i hi).elim ((h.done ho).2 i) id⟩⟩

theorem After.going {env : Env} {F : Counted → Prop} {s s' : St} {ok : Prop} (h : After env F s ok s') (ho : ok) : Going env s' :=
  ⟨h.cached, h.sums, (h.done ho).1⟩

namespace Counts
variable {α β δ : Type} {env : Env} {F G : Counted → Prop} {s : St}

theorem congr {x : M α} (h : Counts env x F s) (e : ∀ i, F i ↔ G i) : Counts env x G s :=
  fun hs => (h hs).congr (fun i => (e i).mp) fun _ i hi => Or.inl ((e i).mpr hi)

/-- A step that leaves alone what is counted and what was read. -/
theorem quiet {x : M α} (h : (go x env s).2.counted = s.counted ∧ (go x env s).2.refused = s.refused ∧
    (go x env s).2.manifests = s.manifests ∧ (go x env s).2.npm = s.npm) : Counts env x (fun _ => False) s := by
  obtain ⟨h1, h2, h3, h4⟩ := h
  refine fun hs => ⟨⟨?_, ?_⟩, ⟨?_, ?_, ?_, ?_⟩, ?_, ?_, ?_, fun _ => ⟨h2 ▸ hs.refused, fun _ h => h.elim⟩⟩
  · unfold St.items; rw [h3, h1]; exact hs.cached.manifests
  · unfold St.items; rw [h4, h1]; exact hs.cached.npm
  · unfold St.items; rw [h1]; exact hs.sums.nodup
  · rw [h1]; exact hs.sums.weight
  · rw [h1]; exact hs.sums.within
  · unfold St.items; rw [h1, h2]; exact hs.sums.over
  · unfold St.items; rw [h1]; exact fun _ h => h
  · unfold St.items; rw [h1]; exact fun _ h => Or.inl h
  · rw [h2, hs.refused]; exact fun _ _ h => nomatch h

theorem pure {a : α} : Counts env (Pure.pure a : M α) (fun _ => False) s := quiet ⟨rfl, rfl, rfl, rfl⟩
theorem fail {c : Code} {m : String} : Counts env (Haus.Packages.fail c m : M α) F s :=
  fun hs => ⟨hs.cached, hs.sums, fun _ h => h, fun _ h => Or.inl h, fun i n hr => (by rw [show (go _ env s).2 = s from rfl, hs.refused] at hr; cases hr),
    fun ⟨_, h⟩ => nomatch h⟩
theorem throw {e : Err} : Counts env (MonadExcept.throw e : M α) F s :=
  fun hs => ⟨hs.cached, hs.sums, fun _ h => h, fun _ h => Or.inl h, fun i n hr => (by rw [show (go _ env s).2 = s from rfl, hs.refused] at hr; cases hr),
    fun ⟨_, h⟩ => nomatch h⟩

/-- One step after the other: `F`, then `G`, which may be known from what the first gives. -/
theorem bind {x : M α} {f : α → M β} (hx : Counts env x F s) (hf : ∀ a, (go x env s).1 = .ok a → Counts env (f a) G (go x env s).2) :
    Counts env (x >>= f) (fun i => F i ∨ G i) s := by
  intro hs
  have h1 := hx hs
  unfold Counts at hf
  rw [go_bind]
  revert h1 hf
  rcases go x env s with ⟨r, s'⟩
  cases r with
  | error e =>
    intro _ h1
    exact ⟨h1.cached, h1.sums, h1.grows, fun i hi => (h1.only i hi).imp id Or.inl, fun i n hr => Or.inl (h1.refused i n hr), fun ⟨_, h⟩ => nomatch h⟩
  | ok a =>
    intro hf h1
    have h2 := hf a rfl (h1.going ⟨a, rfl⟩)
    refine ⟨h2.cached, h2.sums, fun i hi => h2.grows i (h1.grows i hi), fun i hi => ?_, fun i n hr => Or.inr (h2.refused i n hr), fun ho => ⟨(h2.done ho).1, fun i hi => ?_⟩⟩
    · rcases h2.only i hi with h | h
      · exact (h1.only i h).imp id Or.inl
      · exact Or.inr (Or.inr h)
    · rcases hi with hi | hi
      · exact h2.grows i ((h1.done ⟨a, rfl⟩).2 i hi)
      · exact (h2.done ho).2 i hi

theorem bind_get {f : St → M β} (h : Counts env (f s) F s) : Counts env (get >>= f) F s := by
  unfold Counts; rw [go_bind]; exact h
theorem bind_look {g : Tree → δ} {f : δ → M β} (h : Counts env (f (g env.tree)) F s) : Counts env (look g >>= f) F s := by
  unfold Counts; rw [go_bind]; exact h
theorem bind_cfg {f : Config → M β} (h : Counts env (f env.config) F s) : Counts env (cfg >>= f) F s := by
  unfold Counts; rw [go_bind]; exact h

theorem bind_pure {a : α} {f : α → M β} (h : Counts env (f a) F s) : Counts env (Pure.pure a >>= f) F s := by
  unfold Counts; rw [go_bind]; exact h
theorem bind_throw {e : Err} {f : α → M β} : Counts env (MonadExcept.throw e >>= f) F s := by
  unfold Counts; rw [go_bind]; exact throw

/-- What a step that counts leaves, and what its value says (`Pure`), in one. -/
theorem value {x : M α} {v : Option α} (h : Pure env x v) (htr : Tr env.view s) {a : α} (ha : (go x env s).1 = .ok a) :
    v = some a ∧ Tr env.view (go x env s).2 := by
  have := h s.core s ⟨htr, rfl⟩
  revert this ha
  rcases go x env s with ⟨r, s'⟩
  rintro rfl ⟨h1, h2⟩
  exact ⟨h2, h1.1⟩

end Counts

section Each
variable {env : Env} {s : St}

theorem Counts.count {i : Counted} {n : Nat} (hn : n = i.weight env.tree env.config) : Counts env (count i n) (· = i) s := by
  intro hs
  unfold Haus.Packages.count
  rw [go_bind, go_get]
  dsimp only
  by_cases hi : i ∈ s.counted.map (·.1)
  · rw [ite_eq_left_of_eq_true _ _ (eq_true hi)]
    exact (After.refl hs).congr (fun _ h => h.elim) fun _ j hj => Or.inr (hj ▸ hi)
  rw [ite_eq_right_of_eq_false _ _ (eq_false hi), go_bind, go_cfg]
  dsimp only
  by_cases hlt : together s.counted i + n > i.limit env.config.limits
  · rw [ite_eq_left_of_eq_true _ _ (eq_true hlt), go_bind, go_modify]
    refine ⟨⟨hs.cached.manifests, hs.cached.npm⟩, ⟨hs.sums.nodup, hs.sums.weight, hs.sums.within, fun j m hr => ?_⟩, fun _ h => h, fun _ h => Or.inl h,
      fun j m hr => ?_, fun ⟨_, h⟩ => nomatch h⟩
    · cases hr; exact ⟨hi, hn, hlt⟩
    · cases hr; rfl
  · rw [ite_eq_right_of_eq_false _ _ (eq_false hlt), go_modify]
    have sub : ∀ j ∈ s.items, j ∈ St.items { s with counted := (i, n) :: s.counted } := fun j h => List.mem_cons_of_mem _ h
    refine ⟨⟨fun d m h => (hs.cached.manifests d m h).imp (sub _) (sub _), fun p r h => (hs.cached.npm p r h).imp (sub _) (sub _)⟩,
      ⟨List.nodup_cons.mpr ⟨hi, hs.sums.nodup⟩, fun x hx => ?_, fun j => ?_, fun j m hr => ?_⟩, sub, fun j hj => ?_, fun j m hr => ?_,
      fun _ => ⟨hs.refused, fun j hj => hj ▸ List.mem_cons_self⟩⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · exact hn
      · exact hs.sums.weight x hx
    · show together ((i, n) :: s.counted) j ≤ _
      rw [together_cons]
      split
      · rename_i hk
        rw [Counted.with_together hk, Counted.with_limit hk]; simp only at hlt ⊢; omega
      · have := hs.sums.within j; omega
    · exact absurd (hs.refused.symm.trans hr) (fun h => nomatch h)
    · exact (List.mem_cons.mp hj).elim Or.inr Or.inl
    · exact absurd (hs.refused.symm.trans hr) (fun h => nomatch h)

theorem Counts.listDir {d : Path} : Counts env (listDir d) (· = .dir d) s := by
  unfold Haus.Packages.listDir
  exact Counts.bind_look (Counts.bind_cfg (Counts.count rfl))

theorem Counts.listDirs : ∀ {ds : List Path} {s : St}, Counts env (listDirs ds) (fun i => ∃ d ∈ ds, i = .dir d) s
  | [], _ => Counts.pure.congr fun _ => ⟨fun h => h.elim, fun ⟨_, h, _⟩ => nomatch h⟩
  | d :: ds, _ => (Counts.bind Counts.listDir fun _ _ => Counts.listDirs (ds := ds)).congr fun i => by simp

/-- Opening a file: its bytes if it is within its limit, and nothing changes but the files opened. -/
theorem go_openSized {p : Path} {limit : Nat} {tl : Nat → Err} : ∃ rs, (go (openSized p limit tl) env s).2 = { s with reads := rs } ∧
    ∀ bs, (go (openSized p limit tl) env s).1 = .ok bs → env.tree.at? p = some (.file bs) ∧ fileBytes env.tree p limit = some bs := by
  unfold openSized fileBytes
  rw [go_bind, go_read]
  dsimp only
  cases env.tree.at? p with
  | none => exact ⟨s.reads, rfl, fun _ h => nomatch h⟩
  | some e =>
    cases e with
    | file bs =>
      dsimp only
      rw [go_bind, go_get]
      dsimp only
      have last : ∀ rs, ∃ rs', (go (if bs.length > limit then (MonadExcept.throw (tl bs.length) : M Unit) >>= fun _ => Pure.pure bs else Pure.pure bs) env { s with reads := rs }).2 =
          { s with reads := rs' } ∧ ∀ bs', (go (if bs.length > limit then (MonadExcept.throw (tl bs.length) : M Unit) >>= fun _ => Pure.pure bs else Pure.pure bs) env { s with reads := rs }).1 = .ok bs' →
            some (Entry.file bs) = some (.file bs') ∧ (if bs.length > limit then none else some bs) = some bs' := by
        intro rs
        by_cases hlt : bs.length > limit
        · rw [ite_eq_left_of_eq_true _ _ (eq_true hlt), go_bind]
          exact ⟨rs, rfl, fun _ h => nomatch h⟩
        · rw [ite_eq_right_of_eq_false _ _ (eq_false hlt), ite_eq_right_of_eq_false _ _ (eq_false hlt)]
          exact ⟨rs, rfl, fun _ h => by cases h; exact ⟨rfl, rfl⟩⟩
      by_cases hp : p ∉ s.reads
      · rw [ite_eq_left_of_eq_true _ _ (eq_true hp), go_bind, go_modify]; exact last _
      · rw [ite_eq_right_of_eq_false _ _ (eq_false hp)]; exact last s.reads
    | dir => exact ⟨s.reads, rfl, fun _ h => nomatch h⟩
    | link _ => exact ⟨s.reads, rfl, fun _ h => nomatch h⟩
    | other => exact ⟨s.reads, rfl, fun _ h => nomatch h⟩

theorem Counts.openFile {p : Path} {limit : Nat} {tl : Nat → Err} :
    Counts env (openFile p limit tl) (fun i => i = .text p ∧ (fileBytes env.tree p limit).isSome) s := by
  unfold Haus.Packages.openFile
  obtain ⟨rs, h1, h2⟩ := go_openSized (env := env) (s := s) (p := p) (limit := limit) (tl := tl)
  refine (Counts.bind (F := fun _ => False) (Counts.quiet (by rw [h1]; exact ⟨rfl, rfl, rfl, rfl⟩)) fun bs hbs => ?_).congr fun _ => ⟨fun h => h.resolve_left id, Or.inr⟩
  obtain ⟨e1, e2⟩ := h2 bs hbs
  apply Counts.bind_cfg
  refine (Counts.bind (Counts.count (by simp only [Counted.weight, e1])) fun _ _ => Counts.pure).congr fun i => ?_
  simp [e2]

/-- What opening the file `name` of the package in `dir` counts: the directory, and the file if there is one within its limit. -/
def pkgFoot (t : Tree) (dir : Path) (name : String) (limit : Nat) (i : Counted) : Prop :=
  i = .dir dir ∨ i = .text (dir ++ [name]) ∧ ∃ bs, pkgFile t dir name limit = some (some bs)

theorem Counts.openPackageFile {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String} :
    Counts env (openPackageFile dir name limit code owner) (pkgFoot env.tree dir name limit) s := by
  unfold Haus.Packages.openPackageFile
  refine (Counts.bind (G := fun i => i = .text (dir ++ [name]) ∧ ∃ bs, pkgFile env.tree dir name limit = some (some bs))
    Counts.listDir fun _ _ => Counts.bind_look ?_).congr fun _ => Iff.rfl
  unfold pkgFile
  rcases h : env.tree.childKind? dir name with _ | ⟨_ | _ | _ | _⟩ <;> dsimp only
  · exact Counts.pure.congr fun _ => ⟨False.elim, fun ⟨_, _, h⟩ => nomatch h⟩
  · exact Counts.fail
  · refine (Counts.bind Counts.openFile fun _ _ => Counts.pure).congr fun i => ?_
    cases fileBytes env.tree (dir ++ [name]) limit <;> simp
  · exact Counts.fail
  · exact Counts.fail

/-- Keeping what was read, once it is counted. -/
theorem Counts.keep {β : Type} {g : St → St} {f : Unit → M β} (hg : ∀ s', (g s').counted = s'.counted ∧ (g s').refused = s'.refused)
    (hc : Going env s → Cached (g s)) (h : Counts env (f ()) (fun _ => False) (g s)) : Counts env (modify g >>= f) (fun _ => False) s := by
  intro hs
  obtain ⟨h1, h2⟩ := hg s
  have hs' : Going env (g s) := ⟨hc hs, ⟨by unfold St.items; rw [h1]; exact hs.sums.nodup, by rw [h1]; exact hs.sums.weight, by rw [h1]; exact hs.sums.within,
    by unfold St.items; rw [h1, h2]; exact hs.sums.over⟩, by rw [h2]; exact hs.refused⟩
  rw [go_bind, go_modify]
  have := h hs'
  refine ⟨this.cached, this.sums, fun i hi => this.grows i ?_, fun i hi => (this.only i hi).imp (fun h => ?_) id, this.refused, this.done⟩
  · unfold St.items; rw [h1]; exact hi
  · unfold St.items at h; rwa [h1] at h

theorem manifest_bytes {t : Tree} {dir : Path} {name : String} {limit : Nat} {r : Option (List UInt8)} (h : pkgFile t dir name limit = some r) :
    ∀ i, pkgFoot t dir name limit i ↔ i = .dir dir ∨ i = .text (dir ++ [name]) ∧ r.isSome := by
  intro i
  unfold pkgFoot
  rw [h]
  cases r <;> simp

theorem Counts.manifestOf {dir : Path} {shown : String} (htr : Tr env.view s) :
    Counts env (manifestOf dir shown) (pkgFoot env.tree dir "package.haus" env.config.limits.manifest) s := by
  unfold Haus.Packages.manifestOf
  apply Counts.bind_get
  split
  · rename_i m hm
    intro hs
    refine (After.refl hs).congr (fun _ h => h.elim) fun _ i hi => Or.inr ?_
    obtain ⟨h1, h2⟩ := hs.cached.manifests dir m (lookup_mem hm)
    rcases hi with rfl | ⟨rfl, _⟩ <;> assumption
  · apply Counts.bind_cfg
    intro hs
    have hfoot := Counts.openPackageFile (env := env) (s := s) (dir := dir) (name := "package.haus") (limit := env.config.limits.manifest) (code := .packageManifest)
      (owner := shown) hs
    refine ((Counts.bind (G := fun _ => False) Counts.openPackageFile fun r hr => ?_).congr fun i => ⟨fun h => h.resolve_right id, Or.inl⟩) hs
    obtain ⟨hv, -⟩ := Counts.value Pure.openPackageFile htr hr
    split
    · exact Counts.pure
    · rename_i bytes
      have hin := (hfoot.done ⟨_, hr⟩).2
      split
      · refine Counts.bind_pure (Counts.keep (fun _ => ⟨rfl, rfl⟩) (fun hs' => ⟨fun d m' hd => ?_, hs'.cached.npm⟩) Counts.pure)
        rcases List.mem_cons.mp hd with e | hd
        · cases e
          exact ⟨hin _ (Or.inl rfl), hin _ (Or.inr ⟨rfl, bytes, hv⟩)⟩
        · exact hs'.cached.manifests d m' hd
      · exact Counts.bind_throw

/--
All that opening a package's file counts is counted, also when the file can't
be read, unless the build ends over a limit: the directory was listed.
-/
theorem openPackageFile_all {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String} (htr : Tr env.view s) (hs : Going env s)
    (hr : (go (Haus.Packages.openPackageFile dir name limit code owner) env s).2.refused = none) :
    ∀ i, pkgFoot env.tree dir name limit i → i ∈ (go (Haus.Packages.openPackageFile dir name limit code owner) env s).2.items := by
  have h1 := Counts.openPackageFile (env := env) (s := s) (dir := dir) (name := name) (limit := limit) (code := code) (owner := owner) hs
  have h2 := Pure.openPackageFile (env := env) (dir := dir) (name := name) (limit := limit) (code := code) (owner := owner) s.core s ⟨htr, rfl⟩
  cases hv : pkgFile env.tree dir name limit with
  | some r =>
    rw [hv] at h2
    revert h1 h2 hr
    rcases go (Haus.Packages.openPackageFile dir name limit code owner) env s with ⟨r', s'⟩
    cases r' with
    | ok a => exact fun _ h1 _ => (h1.done ⟨a, rfl⟩).2
    | error e => intro hr _ h2; rcases h2.2 with h | h <;> simp_all
  | none =>
    rintro i (rfl | ⟨_, bs, h⟩)
    · -- The listing comes first.
      have h3 := Counts.listDir (env := env) (s := s) (d := dir) hs
      have h4 := Pure.listDir (env := env) (d := dir) s.core s ⟨htr, rfl⟩
      revert hr
      unfold Haus.Packages.openPackageFile
      rw [go_bind]
      revert h3 h4
      rcases go (Haus.Packages.listDir dir) env s with ⟨r', s'⟩
      cases r' with
      | error e => intro _ h4 hr; rcases h4.2 with h | h <;> simp_all
      | ok a =>
        intro h3 _ _
        have hin := (h3.done ⟨a, rfl⟩).2 _ rfl
        have hg := h3.going ⟨a, rfl⟩
        dsimp only
        have rest : Counts env (do
            match ← look (·.childKind? dir name) with
            | none => Pure.pure none
            | some .file =>
              let bs ← Haus.Packages.openFile (dir ++ [name]) limit fun size =>
                ⟨code, s!"the {name} of {owner} has {size} bytes, more than {limit}; it is not read"⟩
              Pure.pure (some bs)
            | some (.link _) => Haus.Packages.fail .packagePath s!"the {name} of {owner} is a symbolic link; it is not read"
            | some _ => Haus.Packages.fail .packagePath s!"the {name} of {owner} is not a regular file; it is not read")
            (fun i => i = .text (dir ++ [name]) ∧ env.tree.childKind? dir name = some .file ∧ (fileBytes env.tree (dir ++ [name]) limit).isSome) s' := by
          apply Counts.bind_look
          rcases h : env.tree.childKind? dir name with _ | ⟨_ | _ | _ | _⟩ <;> dsimp only
          · exact Counts.pure.congr fun _ => ⟨False.elim, fun ⟨_, h, _⟩ => nomatch h⟩
          · exact Counts.fail
          · exact (Counts.bind Counts.openFile fun _ _ => Counts.pure).congr fun i => by simp
          · exact Counts.fail
          · exact Counts.fail
        exact (rest hg).grows _ hin
    · rw [hv] at h; cases h

theorem Counts.packageJsonOf {dir : Path} {owner : String} (htr : Tr env.view s) :
    Counts env (Haus.Packages.packageJsonOf dir owner) (pkgFoot env.tree dir "package.json" env.config.limits.packageJson) s ∧
    (Going env s → (go (Haus.Packages.packageJsonOf dir owner) env s).2.refused = none →
      ∀ i, pkgFoot env.tree dir "package.json" env.config.limits.packageJson i → i ∈ (go (Haus.Packages.packageJsonOf dir owner) env s).2.items) := by
  have main : Counts env (Haus.Packages.packageJsonOf dir owner) (pkgFoot env.tree dir "package.json" env.config.limits.packageJson) s := by
    unfold Haus.Packages.packageJsonOf
    apply Counts.bind_get
    split
    · rename_i r hr
      intro hs
      refine (After.refl hs).congr (fun _ h => h.elim) fun _ i hi => Or.inr ?_
      obtain ⟨h1, h2⟩ := hs.cached.npm _ r (lookup_mem hr)
      rw [List.dropLast_concat] at h1
      rcases hi with rfl | ⟨rfl, _⟩ <;> assumption
    · apply Counts.bind_cfg
      intro hs
      have hfoot := Counts.openPackageFile (env := env) (s := s) (dir := dir) (name := "package.json") (limit := env.config.limits.packageJson)
        (code := .fileTooLarge) (owner := owner) hs
      refine ((Counts.bind (G := fun _ => False) Counts.openPackageFile fun r hr => ?_).congr fun i => ⟨fun h => h.resolve_right id, Or.inl⟩) hs
      obtain ⟨hv, -⟩ := Counts.value Pure.openPackageFile htr hr
      split
      · exact Counts.pure
      · rename_i bytes
        have hin := (hfoot.done ⟨_, hr⟩).2
        refine Counts.keep (fun _ => ⟨rfl, rfl⟩) (fun hs' => ⟨hs'.cached.manifests, fun p r hp => ?_⟩) Counts.pure
        rcases List.mem_cons.mp hp with e | hp
        · cases e
          exact ⟨by rw [List.dropLast_concat]; exact hin _ (Or.inl rfl), hin _ (Or.inr ⟨rfl, bytes, hv⟩)⟩
        · exact hs'.cached.npm p r hp
  refine ⟨main, fun hs => ?_⟩
  have hd := (main hs).done
  revert hd
  -- It fails only where opening the file does.
  have key : ∀ e, (go (Haus.Packages.packageJsonOf dir owner) env s).1 = .error e → (go (Haus.Packages.packageJsonOf dir owner) env s).2 =
      (go (Haus.Packages.openPackageFile dir "package.json" env.config.limits.packageJson .fileTooLarge owner) env s).2 := by
    intro e
    unfold Haus.Packages.packageJsonOf
    rw [go_bind, go_get]
    dsimp only
    split
    · intro h; cases h
    · rw [go_bind, go_cfg]
      dsimp only
      rw [go_bind]
      rcases go (Haus.Packages.openPackageFile dir "package.json" env.config.limits.packageJson .fileTooLarge owner) env s with ⟨r, s'⟩
      cases r with
      | error e => intro _; rfl
      | ok a => cases a <;> (intro h; cases h)
  cases hr : (go (Haus.Packages.packageJsonOf dir owner) env s).1 with
  | ok a => exact fun hd _ => (hd ⟨a, rfl⟩).2
  | error e =>
    rw [key e hr]
    exact fun _ => openPackageFile_all htr hs

theorem Counts.lenientNpm {dir : Path} {owner : String} (htr : Tr env.view s) :
    Counts env (lenientNpm dir owner) (pkgFoot env.tree dir "package.json" env.config.limits.packageJson) s := by
  intro hs
  obtain ⟨h1, h2⟩ := Counts.packageJsonOf (env := env) (s := s) (dir := dir) (owner := owner) htr
  replace h1 := h1 hs
  replace h2 := h2 hs
  unfold Haus.Packages.lenientNpm
  rw [go_tryCatch]
  revert h1 h2
  rcases go (Haus.Packages.packageJsonOf dir owner) env s with ⟨r, s'⟩
  cases r with
  | ok a => exact fun h1 _ => h1
  | error e =>
    intro h1 h2
    dsimp only
    unfold Haus.Packages.endIfRefused
    rw [go_bind, go_bind, go_get]
    dsimp only
    cases hr : s'.refused with
    | some x =>
      simp only [Option.isSome_some, ↓reduceIte, go_throw]
      exact ⟨h1.cached, h1.sums, h1.grows, h1.only, h1.refused, fun ⟨_, h⟩ => nomatch h⟩
    | none =>
      simp only [Option.isSome_none, Bool.false_eq_true, ↓reduceIte, go_pure]
      exact ⟨h1.cached, h1.sums, h1.grows, h1.only, h1.refused, fun _ => ⟨hr, h2 hr⟩⟩

theorem Counts.copyNpm {dir : Path} {owner : String} (htr : Tr env.view s) :
    Counts env (copyNpm env.config dir owner) (fun i => env.config.checkVersions = true ∧ pkgFoot env.tree dir "package.json" env.config.limits.packageJson i) s := by
  unfold Haus.Packages.copyNpm
  split
  · rename_i h; exact (Counts.lenientNpm htr).congr fun i => by simp [h]
  · rename_i h; exact Counts.pure.congr fun i => by simp [h]

/-- The parts of the state that counting is about. -/
abbrev Same4 (s s' : St) : Prop := s'.counted = s.counted ∧ s'.refused = s.refused ∧ s'.manifests = s.manifests ∧ s'.npm = s.npm

theorem Counts.of_same {α : Type} {x : M α} (h : Triple env (Same4 s) x (fun _ => Same4 s) (Same4 s)) : Counts env x (fun _ => False) s :=
  Counts.quiet (h.final ⟨rfl, rfl, rfl, rfl⟩)

theorem Counts.candidates {imp : Importer} {name : String} : Counts env (candidates imp name) (fun _ => False) s := by
  refine Counts.of_same ?_
  unfold Haus.Packages.candidates
  refine Triple.bind_modify' (fun _ h => h) ?_
  tdone

theorem Counts.checkNames {imp : Import} {types : List String} {what : String} : Counts env (checkNames imp types what) (fun _ => False) s :=
  Counts.of_same checkNames_spec

theorem Counts.decodeScan {bytes : List UInt8} {what : String} : Counts env (decodeScan bytes what) (fun _ => False) s :=
  Counts.of_same (decodeScan_spec fun _ h => h)

theorem Counts.noteImports {k : Nat} : Counts env (noteImports k) (fun _ => False) s :=
  Counts.of_same (Triple.modify fun _ h => h)

theorem Counts.checkVersion {config : Config} {m : Manifest} {npm : Option NpmInfo} {owner : String} :
    Counts env (checkVersion config m npm owner) (fun _ => False) s := Counts.of_same checkVersion_spec

theorem Counts.checkNoFiles {m : Manifest} {sc : Scanned} : Counts env (checkNoFiles m sc) (fun _ => False) s :=
  Counts.of_same checkNoFiles_spec

theorem Counts.countFile {what : String} : Counts env (countFile what) (fun _ => False) s := by
  refine Counts.of_same ?_
  unfold Haus.Packages.countFile
  apply Triple.bind_cfg
  apply Triple.bind_get'; intro _ _
  dsimp only
  split
  · exact Triple.bind_fail fun _ h => h
  · exact Triple.modify fun _ h => h

theorem Counts.classify {c : Class} : Counts env (classify c) (fun _ => False) s := by
  refine Counts.of_same ?_
  unfold Haus.Packages.classify
  apply Triple.bind_get'; intro _ _
  split
  · exact Triple.bind_modify' (fun _ h => h) (Triple.pure fun _ h => h)
  · exact Triple.throw fun _ h => h

end Each

/-! ## What a target counts -/

/-- `T`'s schema, as `load` reads it: who imports, and its imports. -/
def Scan (V : View) : Target → Importer → List Import → Prop
  | .file p, importer, imps => ∃ bs sc, fileBytes V.tree p V.limits.schemaFile = some bs ∧ decodeV bs = some sc ∧
      importer = .app p ∧ imps = sc.imports
  | .copy d, importer, imps => ∃ m bs sc, manifestV V d = some (some m) ∧
      pkgFile V.tree d "schema.haus" V.limits.schemaFile = some (some bs) ∧ decodeV bs = some sc ∧
      importer = .pkg d m.name ∧ imps = sc.imports

/-- What resolving the import `imp` of `importer` counts itself, before it loads anything. -/
def impFoot (V : View) (importer : Importer) (imp : Import) (i : Counted) : Prop :=
  match imp.module, importer with
  | .file path, .app p => ∃ d ∈ fileDirs V.tree V.base p path, i = .dir d
  | .pkg name _, _ => ∃ cands, candV V name = some cands ∧ ∃ c ∈ cands, pkgFoot V.tree c.1 "package.haus" V.limits.manifest i
  | _, _ => False

/-- The files and directories of `T` itself. -/
def ownFoot (V : View) : Target → Counted → Prop
  | .file p, i => i = .text p
  | .copy d, i => pkgFoot V.tree d "package.haus" V.limits.manifest i ∨ pkgFoot V.tree d "schema.haus" V.limits.schemaFile i ∨
      (V.checkVersions = true ∧ pkgFoot V.tree d "package.json" V.limits.packageJson i)

/-- What loading `T` counts, but for the targets it loads: a property of the tree. -/
def foot (V : View) (T : Target) (i : Counted) : Prop :=
  ownFoot V T i ∨ ∃ importer imps, Scan V T importer imps ∧ ∃ imp ∈ imps, impFoot V importer imp i

/-! ## What a run has counted -/

section Cnt
variable {env : Env} {B : Counted → Prop}

/-- What is counted in the state is of `B`, or of a target started. -/
def Covered (env : Env) (B : Counted → Prop) (s : St) (i : Counted) : Prop := B i ∨ ∃ T ∈ startedOf s.core, foot env.view T i

/--
A state of a run that goes on: what is counted is of `B` or of the targets
started, and has all of the targets finished; the targets `L` are started,
and `K` is counted.
-/
structure Cnt (env : Env) (B : Counted → Prop) (L : Target → Prop) (K : Counted → Prop) (s : St) : Prop where
  tr : Tr env.view s
  going : Going env s
  only : ∀ i ∈ s.items, Covered env B s i
  finished : ∀ T ∈ s.finished, ∀ i, foot env.view T i → i ∈ s.items
  started : ∀ T, L T → T ∈ startedOf s.core
  counted : ∀ i, K i → i ∈ s.items

/-- A state in which a run ended. -/
structure CntE (env : Env) (B : Counted → Prop) (s : St) : Prop where
  sums : Sums env s
  only : ∀ i ∈ s.items, Covered env B s i
  refused : ∀ i n, s.refused = some (i, n) → Covered env B s i

theorem Cnt.ended {L : Target → Prop} {K : Counted → Prop} {s : St} (h : Cnt env B L K s) : CntE env B s :=
  ⟨h.going.sums, h.only, fun i n hr => by rw [h.going.refused] at hr; cases hr⟩

/-- A state after a step that failed: the run ends there, or, unless a limit ended it, goes on as if nothing had happened. -/
def CntF (env : Env) (B : Counted → Prop) (L : Target → Prop) (K : Counted → Prop) (s : St) : Prop :=
  CntE env B s ∧ (s.refused = none → Cnt env B L K s)

/-- A step that leaves the core alone, in a run. -/
theorem Cnt.stepF {α : Type} {x : M α} {v : Option α} {F : Counted → Prop} {L : Target → Prop} {K : Counted → Prop} (hp : Pure env x v)
    (hc : ∀ s, Tr env.view s → Counts env x F s) (hF : ∀ i, F i → B i ∨ ∃ T, L T ∧ foot env.view T i) :
    Triple env (Cnt env B L K) x (fun r s => Cnt env B L (fun i => K i ∨ F i) s ∧ v = some r) (CntF env B L K) := by
  intro s hs
  have h1 := hp s.core s ⟨hs.tr, rfl⟩
  have h2 := hc s hs.tr hs.going
  have cov : ∀ s' : St, s'.core = s.core → ∀ i, Covered env B s i ∨ F i → Covered env B s' i := by
    intro s' e i hi
    rcases hi with hi | hi
    · unfold Covered at hi ⊢; rwa [e]
    · exact (hF i hi).imp id fun ⟨T, h1, h2⟩ => ⟨T, by rw [e]; exact hs.started T h1, h2⟩
  revert h1 h2
  rcases go x env s with ⟨r, s'⟩
  cases r with
  | error e =>
    intro h1 h2
    refine ⟨⟨h2.sums, fun i hi => cov s' h1.1.2 i ((h2.only i hi).imp (hs.only i) id), fun i n hr => cov s' h1.1.2 i (Or.inr (h2.refused i n hr))⟩, fun hr =>
      ⟨h1.1.1, ⟨h2.cached, h2.sums, hr⟩, fun i hi => cov s' h1.1.2 i ((h2.only i hi).imp (hs.only i) id), fun T hT i hi => h2.grows i (hs.finished T ?_ i hi),
        fun T hT => by rw [h1.1.2]; exact hs.started T hT, fun i hi => h2.grows i (hs.counted i hi)⟩⟩
    rwa [show s'.finished = s.finished from congrArg Core.finished h1.1.2] at hT
  | ok a =>
    intro h1 h2
    refine ⟨⟨h1.1.1, h2.going ⟨a, rfl⟩, fun i hi => cov s' h1.1.2 i ((h2.only i hi).imp (hs.only i) id), fun T hT i hi => h2.grows i (hs.finished T ?_ i hi),
      fun T hT => by rw [h1.1.2]; exact hs.started T hT, fun i hi => hi.elim (fun h => h2.grows i (hs.counted i h)) ((h2.done ⟨a, rfl⟩).2 i)⟩, h1.2⟩
    rwa [show s'.finished = s.finished from congrArg Core.finished h1.1.2] at hT

theorem Cnt.step {α : Type} {x : M α} {v : Option α} {F : Counted → Prop} {L : Target → Prop} {K : Counted → Prop} (hp : Pure env x v)
    (hc : ∀ s, Tr env.view s → Counts env x F s) (hF : ∀ i, F i → B i ∨ ∃ T, L T ∧ foot env.view T i) :
    Triple env (Cnt env B L K) x (fun r s => Cnt env B L (fun i => K i ∨ F i) s ∧ v = some r) (CntE env B) :=
  Triple.mono (Cnt.stepF hp hc hF) (fun _ h => h) (fun _ _ h => h) (fun _ h => h.1)

/-- A step that counts nothing. -/
theorem Cnt.quiet {α : Type} {x : M α} {v : Option α} {L : Target → Prop} {K : Counted → Prop} (hp : Pure env x v)
    (hc : ∀ s, Tr env.view s → Counts env x (fun _ => False) s) :
    Triple env (Cnt env B L K) x (fun r s => Cnt env B L K s ∧ v = some r) (CntE env B) :=
  Triple.mono (Cnt.step hp hc fun _ h => h.elim) (fun _ h => h)
    (fun _ _ h => ⟨⟨h.1.tr, h.1.going, h.1.only, h.1.finished, h.1.started, fun i hi => h.1.counted i (Or.inl hi)⟩, h.2⟩) (fun _ h => h)

theorem Cnt.mono {L L' : Target → Prop} {K K' : Counted → Prop} {s : St} (h : Cnt env B L K s) (hL : ∀ T, L' T → L T) (hK : ∀ i, K' i → K i) : Cnt env B L' K' s :=
  ⟨h.tr, h.going, h.only, h.finished, fun T hT => h.started T (hL T hT), fun i hi => h.counted i (hK i hi)⟩

/-- A change of the state that counts nothing, starts no fewer targets and finishes none, or one whose own is counted. -/
theorem Cnt.change {g : St → St} {L L' : Target → Prop} {K : Counted → Prop} {s : St} (h : Cnt env B L K s) (h4 : Same4 s (g s))
    (hst : ∀ T, T ∈ startedOf s.core ∨ L' T → T ∈ startedOf (g s).core)
    (hf : ∀ T ∈ (g s).finished, T ∈ s.finished ∨ ∀ i, foot env.view T i → K i) : Cnt env B L' K (g s) := by
  obtain ⟨h1, h2, h3, h4⟩ := h4
  have e : (g s).items = s.items := by unfold St.items; rw [h1]
  refine ⟨⟨by rw [h3]; exact h.tr.manifests, by rw [h4]; exact h.tr.npm⟩, ⟨⟨by rw [h3, e]; exact h.going.cached.manifests, by rw [h4, e]; exact h.going.cached.npm⟩,
    ⟨by rw [e]; exact h.going.sums.nodup, by rw [h1]; exact h.going.sums.weight, by rw [h1]; exact h.going.sums.within, by rw [h1, h2, e]; exact h.going.sums.over⟩,
    by rw [h2]; exact h.going.refused⟩, ?_, ?_, fun T hT => hst T (Or.inr hT), by rw [e]; exact h.counted⟩
  · rw [e]; exact fun i hi => (h.only i hi).imp id fun ⟨T, h1, h2⟩ => ⟨T, hst T (Or.inl h1), h2⟩
  · rw [e]
    exact fun T hT i hi => (hf T hT).elim (fun h' => h.finished T h' i hi) fun h' => h.counted i (h' i hi)

/-- `load` counts what the targets it starts say, and all of the target loaded. -/
def LoadCnt (env : Env) (B : Counted → Prop) (loadFn : Target → M Loaded) : Prop :=
  ∀ T L K, Triple env (Cnt env B L K) (loadFn T) (fun _ => Cnt env B L K) (CntE env B)

theorem resolveImport_cnt {loadFn : Target → M Loaded} {importer : Importer} {imp : Import} {L : Target → Prop} {K : Counted → Prop} (hload : LoadCnt env B loadFn)
    (hF : ∀ i, impFoot env.view importer imp i → ∃ T, L T ∧ foot env.view T i) :
    Triple env (Cnt env B L K) (resolveImport loadFn importer imp) (fun _ => Cnt env B L (fun i => K i ∨ impFoot env.view importer imp i)) (CntE env B) := by
  unfold resolveImport
  unfold impFoot at hF ⊢
  split
  · rename_i heq
    rw [heq]
    exact Triple.pure fun _ h => h.mono (fun _ h => h) fun _ h => h.resolve_right (by simp)
  · rename_i path heq
    rw [heq] at hF ⊢
    split
    · exact Triple.fail fun _ h => h.ended
    rename_i p
    dsimp only at hF ⊢
    apply Triple.bind_ask
    apply Triple.bind_look
    refine Triple.bind (Triple.mono (Cnt.step Pure.listDirs (fun _ _ => Counts.listDirs) fun i hi => Or.inr (hF i hi)) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
    repeat (first
      | exact Triple.fail fun _ h => h.ended
      | exact Triple.bind_fail fun _ h => h.ended
      | exact Triple.pure fun _ h => h
      | refine Triple.bind (hload _ _ _) fun _ => ?_
      | refine Triple.bind (Triple.mono (Cnt.quiet Pure.checkNames fun _ _ => Counts.checkNames) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
      | with_reducible apply Triple.bind_look
      | split
      | dsimp only)
  · rename_i name major heq
    rw [heq] at hF ⊢
    have e : ∀ i, (match importer with | _ => ∃ cands, candV env.view name = some cands ∧ ∃ c ∈ cands, pkgFoot env.view.tree c.1 "package.haus" env.view.limits.manifest i) =
        ∃ cands, candV env.view name = some cands ∧ ∃ c ∈ cands, pkgFoot env.view.tree c.1 "package.haus" env.view.limits.manifest i := fun _ => rfl
    dsimp only at hF ⊢
    refine Triple.bind (Cnt.quiet Pure.candidates fun _ _ => Counts.candidates) fun cands => Triple.pre_and fun hc => ?_
    refine Triple.bind (Triple.mono (Triple.forIn (b := none) (fun rest _ => Cnt env B L fun i => K i ∨ ∃ c ∈ cands, c ∉ rest ∧ pkgFoot env.view.tree c.1 "package.haus" env.view.limits.manifest i) ?_
      fun _ _ h => h) (fun _ h => h.mono (fun _ h => h) fun _ h => h.resolve_right fun ⟨_, h1, h2, _⟩ => h2 h1) (fun _ _ h => h) (fun _ h => h)) fun r => ?_
    · intro c rest b hsuf
      obtain ⟨dir, shown⟩ := c
      have hmem : (dir, shown) ∈ cands := hsuf.subset List.mem_cons_self
      refine Triple.bind (Triple.mono (Cnt.step Pure.manifestOf (fun _ h => Counts.manifestOf h) fun i hi => Or.inr (hF i ⟨cands, hc, _, hmem, hi⟩)) (fun _ h => h)
        (fun _ _ h => h.1.mono (K' := fun i => K i ∨ ∃ c ∈ cands, c ∉ rest ∧ pkgFoot env.view.tree c.1 "package.haus" env.view.limits.manifest i) (fun _ h => h) ?_) (fun _ h => h)) fun mo => ?_
      · rintro i (hi | ⟨c, hc1, hc2, hi⟩)
        · exact Or.inl (Or.inl hi)
        · by_cases hcd : c = (dir, shown)
          · subst hcd; exact Or.inr hi
          · exact Or.inl (Or.inr ⟨c, hc1, fun h => (List.mem_cons.mp h).elim hcd hc2, hi⟩)
      repeat (first
        | exact Triple.fail fun _ h => h.ended
        | exact Triple.bind_fail fun _ h => h.ended
        | exact Triple.pure fun _ h => h
        | refine Triple.bind (hload _ _ _) fun _ => ?_
        | refine Triple.bind (Triple.mono (Cnt.quiet Pure.checkNames fun _ _ => Counts.checkNames) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
        | split
        | dsimp only)
    · refine Triple.pure fun _ h => h.mono (fun _ h => h) fun _ h => h.imp id ?_
      rintro ⟨cands', hc', c, h1, h2⟩
      rw [hc] at hc'; cases hc'
      exact ⟨c, h1, by simp, h2⟩

theorem countFile_cnt {what : String} {L : Target → Prop} {K : Counted → Prop} :
    Triple env (Cnt env B L K) (countFile what) (fun _ => Cnt env B L K) (CntE env B) := by
  unfold countFile
  apply Triple.bind_cfg
  apply Triple.bind_get'; intro _ _
  dsimp only
  split
  · exact Triple.bind_fail fun _ h => h.ended
  · exact Triple.modify fun s h => h.change (g := fun s => { s with count := s.count + 1 }) ⟨rfl, rfl, rfl, rfl⟩ (fun T hT => hT.elim id (h.started T)) fun _ h => Or.inl h

theorem classify_cnt {c : Class} {L : Target → Prop} {K : Counted → Prop} :
    Triple env (Cnt env B L K) (classify c) (fun _ => Cnt env B L K) (CntE env B) := by
  unfold classify
  apply Triple.bind_get'; intro _ _
  split
  · rename_i i cs _
    exact Triple.bind_modify (Cnt env B L K) (fun s h => h.change (g := fun st => { st with classes := cs }) ⟨rfl, rfl, rfl, rfl⟩
      (fun T hT => hT.elim id (h.started T)) fun _ h => Or.inl h) (Triple.pure fun _ h => h)
  · exact Triple.throw fun _ h => h.ended

/-- The imports of a target, each resolved: what each counts itself is counted. -/
theorem imports_cnt {α : Type} {loadFn : Target → M Loaded} {importer : Importer} {imps : List Import} {L : Target → Prop} {K : Counted → Prop} {b : α}
    {body : Import → α → M (ForInStep α)} (hload : LoadCnt env B loadFn)
    (hbody : ∀ imp b, ∃ g : Option Nat → M (ForInStep α), body imp b = resolveImport loadFn importer imp >>= g ∧ ∀ r, ∃ b', g r = pure (.yield b'))
    (hF : ∀ imp ∈ imps, ∀ i, impFoot env.view importer imp i → ∃ T, L T ∧ foot env.view T i) :
    Triple env (Cnt env B L K) (forIn imps b body)
      (fun _ => Cnt env B L fun i => K i ∨ ∃ imp ∈ imps, impFoot env.view importer imp i) (CntE env B) := by
  refine Triple.mono (Triple.forIn (fun rest _ s => ∃ pre, pre ++ rest = imps ∧ Cnt env B L (fun i => K i ∨ ∃ imp ∈ pre, impFoot env.view importer imp i) s) ?_
    fun _ _ h => h) (fun s h => ⟨[], rfl, h.mono (fun _ h => h) fun _ h => h.resolve_right (by simp)⟩) (fun _ s ⟨pre, h, h'⟩ => ?_) (fun _ h => h)
  · intro imp rest b hsuf
    obtain ⟨g, e, hg⟩ := hbody imp b
    rw [e]
    refine Triple.exists_pre fun pre => ?_
    intro s ⟨hpre, hs⟩
    refine Triple.bind (resolveImport_cnt hload (hF imp (hsuf.subset List.mem_cons_self))) (fun r => ?_) s hs
    obtain ⟨b', e'⟩ := hg r
    rw [e']
    refine Triple.pure fun s h => ⟨pre ++ [imp], by rw [← hpre]; simp, h.mono (fun _ h => h) ?_⟩
    rintro i (h | ⟨imp', h1, h2⟩)
    · exact Or.inl (Or.inl h)
    · rcases List.mem_append.mp h1 with h1 | h1
      · exact Or.inl (Or.inr ⟨imp', h1, h2⟩)
      · simp only [List.mem_singleton] at h1; subst h1; exact Or.inr h2
  · rw [List.append_nil] at h; subst h; exact h'

/-- **What loading counts** is what the targets it starts say, all of it for those it finishes. -/
theorem load_cnt {w : Walk} : ∀ n, LoadCnt env B (load w n)
  | 0 => fun _ _ _ => by unfold load; exact Triple.fail fun _ h => h.ended
  | n + 1 => fun T L K => by
    cases T with
    | file p =>
      unfold load
      apply Triple.bind_get'; intro s₀ _
      dsimp only
      split
      · exact Triple.pure fun _ h => h
      · exact Triple.fail fun _ h => h.ended
      refine Triple.bind_modify (Cnt env B (fun T => L T ∨ T = .file p) K) (fun s h => h.change (g := fun s => { s with files := (p, none) :: s.files })
        ⟨rfl, rfl, rfl, rfl⟩ (fun T hT => ?_) fun _ h => Or.inl h) ?_
      · show T ∈ startedOf (s.core.markFile p)
        rw [startedOf_markFile, List.mem_cons]
        exact hT.elim Or.inr fun hT => hT.elim (fun hT => Or.inr (h.started T hT)) Or.inl
      apply Triple.bind_cfg
      refine Triple.bind countFile_cnt fun _ => ?_
      refine Triple.bind (Cnt.step Pure.openFile (fun _ _ => Counts.openFile) fun i hi => Or.inr ⟨.file p, Or.inr rfl, Or.inl hi.1⟩) fun bytes => Triple.pre_and fun hb => ?_
      refine Triple.bind (Cnt.quiet Pure.decodeScan fun _ _ => Counts.decodeScan) fun sc => Triple.pre_and fun hsc => ?_
      refine Triple.bind (Triple.mono (Cnt.quiet Pure.noteImports fun _ _ => Counts.noteImports) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
      refine Triple.bind (imports_cnt (importer := .app p) (load_cnt n) (fun imp b => ⟨_, rfl, fun _ => ⟨_, rfl⟩⟩) fun imp hi i hF =>
        ⟨.file p, Or.inr rfl, Or.inr ⟨_, _, ⟨bytes, sc, hb, hsc, rfl, rfl⟩, imp, (w.perm _).mem_iff.mp hi, hF⟩⟩) fun _ => ?_
      refine Triple.bind_modify (Cnt env B L K) (fun s h => (h.change (L' := L) (g := fun st => { st with files := (p, some sc.types) :: st.files, finished := addNew st.finished (.file p) })
        ⟨rfl, rfl, rfl, rfl⟩ (fun T hT => ?_) fun T hT => ?_).mono (fun _ h => h) fun _ h => Or.inl (Or.inl h)) (Triple.pure fun _ h => h)
      · show T ∈ startedOf (s.core.finishFile p sc.types)
        rw [startedOf_finishFile]; exact hT.elim id fun hT => h.started T (Or.inl hT)
      · refine (mem_addNew_iff.mp hT).imp id ?_
        rintro rfl i (hi | ⟨importer, imps, ⟨bs, sc', h1, h2, rfl, rfl⟩, imp, h3, h4⟩)
        · exact Or.inl (Or.inr ⟨hi, by rw [hb]; rfl⟩)
        · rw [show fileBytes env.view.tree p env.view.limits.schemaFile = some bytes from hb] at h1
          cases h1
          rw [hsc] at h2; cases h2
          exact Or.inr ⟨imp, (w.perm _).mem_iff.mpr h3, h4⟩
    | copy dir =>
      unfold load
      apply Triple.bind_get'; intro s₀ _
      split
      · exact Triple.bind_get' fun _ _ => Triple.pure fun _ h => h
      · exact Triple.fail fun _ h => h.ended
      refine Triple.bind_modify (Cnt env B (fun T => L T ∨ T = .copy dir) K) (fun s h => h.change (g := fun s => { s with copies := (dir, .loading) :: s.copies })
        ⟨rfl, rfl, rfl, rfl⟩ (fun T hT => ?_) fun _ h => Or.inl h) ?_
      · show T ∈ startedOf (s.core.markCopy dir)
        rw [mem_startedOf_markCopy]
        exact hT.elim Or.inr fun hT => hT.elim (fun hT => Or.inr (h.started T hT)) Or.inl
      apply Triple.bind_cfg
      have own : ∀ i, ownFoot env.view (.copy dir) i → B i ∨ ∃ T, (L T ∨ T = .copy dir) ∧ foot env.view T i := fun i hi => Or.inr ⟨_, Or.inr rfl, Or.inl hi⟩
      refine Triple.bind (Cnt.step Pure.manifestOf (fun _ h => Counts.manifestOf h) fun i hi => own i (Or.inl hi)) fun mo => Triple.pre_and fun hm => ?_
      cases mo with
      | none => exact Triple.fail fun _ h => h.ended
      | some m =>
      dsimp only
      refine Triple.bind (Triple.mono (Cnt.step Pure.copyNpm (fun _ h => Counts.copyNpm h) fun i hi => own i (Or.inr (Or.inr hi))) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun npm => ?_
      refine Triple.bind (Triple.mono (checkVersion_spec (P := Cnt env B _ _)) (fun _ h => h) (fun _ _ h => h) (fun _ h => h.ended)) fun _ => ?_
      refine Triple.bind countFile_cnt fun _ => ?_
      refine Triple.bind (Cnt.step Pure.openPackageFile (fun _ _ => Counts.openPackageFile) fun i hi => own i (Or.inr (Or.inl hi))) fun bo => Triple.pre_and fun hbo => ?_
      cases bo with
      | none => exact Triple.fail fun _ h => h.ended
      | some bytes =>
      dsimp only
      refine Triple.bind (Cnt.quiet Pure.decodeScan fun _ _ => Counts.decodeScan) fun sc => Triple.pre_and fun hsc => ?_
      refine Triple.bind (Triple.mono (Cnt.quiet Pure.noteImports fun _ _ => Counts.noteImports) (fun _ h => h) (fun _ _ h => h.1) (fun _ h => h)) fun _ => ?_
      refine Triple.bind (Triple.mono (checkNoFiles_spec (P := Cnt env B _ _)) (fun _ h => h) (fun _ _ h => h) (fun _ h => h.ended)) fun _ => ?_
      refine Triple.bind (imports_cnt (importer := .pkg dir m.name) (load_cnt n)
        (fun imp b => ⟨_, rfl, fun r => by cases r <;> exact ⟨_, rfl⟩⟩) fun imp hi i hF =>
        ⟨.copy dir, Or.inr rfl, Or.inr ⟨_, _, ⟨m, bytes, sc, hm, hbo, hsc, rfl, rfl⟩, imp, (w.perm _).mem_iff.mp hi, hF⟩⟩) fun targets => ?_
      refine Triple.bind classify_cnt fun c => ?_
      refine Triple.bind_modify (Cnt env B L K) (fun s h => (h.change (L' := L) (g := fun st => { st with copies := (dir, .done c) :: st.copies, finished := addNew st.finished (.copy dir) })
        ⟨rfl, rfl, rfl, rfl⟩ (fun T hT => ?_) fun T hT => ?_).mono (fun _ h => h) fun _ h => Or.inl (Or.inl (Or.inl (Or.inl h)))) (Triple.pure fun _ h => h)
      · show T ∈ startedOf (s.core.finishCopy dir s.classes c)
        rw [startedOf_finishCopy]; exact hT.elim id fun hT => h.started T (Or.inl hT)
      · refine (mem_addNew_iff.mp hT).imp id ?_
        rintro rfl i ((hi | hi | hi) | ⟨importer, imps, ⟨m', bs, sc', h0, h1, h2, rfl, rfl⟩, imp, h3, h4⟩)
        · exact Or.inl (Or.inl (Or.inl (Or.inr hi)))
        · exact Or.inl (Or.inr hi)
        · exact Or.inl (Or.inl (Or.inr hi))
        · rw [show manifestV env.view dir = some (some m) from hm] at h0; cases h0
          rw [show pkgFile env.view.tree dir "schema.haus" env.view.limits.schemaFile = some (some bytes) from hbo] at h1; cases h1
          rw [hsc] at h2; cases h2
          exact Or.inr ⟨imp, (w.perm _).mem_iff.mpr h3, h4⟩

/--
**A run that starts only what a successful run finished is within its limits**:
`S` is the last state of that run, `s` any state of the other, from the same
start `B`.
-/
theorem CntE.not_refused {L : Target → Prop} {S s : St} (hS : Cnt env B L B S) (h : CntE env B s) (hst : ∀ T ∈ startedOf s.core, T ∈ S.finished) : s.refused = none := by
  cases hr : s.refused with
  | none => rfl
  | some x =>
    obtain ⟨i, n⟩ := x
    have cov : ∀ j, Covered env B s j → j ∈ S.items := fun j hj => hj.elim (hS.counted j) fun ⟨T, h1, h2⟩ => hS.finished T (hst T h1) j h2
    obtain ⟨h1, rfl, h3⟩ := h.sums.over i n hr
    have h4 := together_le h.sums.nodup h.sums.weight hS.going.sums.weight h1 (fun j hj => cov j (h.only j hj)) (cov i (h.refused i _ hr))
    have h5 := hS.going.sums.within i
    omega

/-! ## Before `load`, and whole runs -/

/-- Before `load`: anything may be counted. -/
abbrev Pre (env : Env) : St → Prop := Cnt env (fun _ => True) (fun _ => False) (fun _ => False)
abbrev PreE (env : Env) : St → Prop := CntE env fun _ => True

theorem Pre.step {α : Type} {x : M α} {v : Option α} {F : Counted → Prop} (hp : Pure env x v) (hc : ∀ s, Tr env.view s → Counts env x F s) :
    Triple env (Pre env) x (fun _ => Pre env) (CntF env (fun _ => True) (fun _ => False) (fun _ => False)) :=
  Triple.mono (Cnt.stepF hp hc fun _ _ => Or.inl trivial) (fun _ h => h) (fun _ _ h => h.1.mono (fun _ h => h) fun _ h => h.elim) (fun _ h => h)

theorem Pre.ended {s : St} (h : Pre env s) : PreE env s := Cnt.ended h

theorem Pre.stepE {α : Type} {x : M α} {v : Option α} {F : Counted → Prop} (hp : Pure env x v) (hc : ∀ s, Tr env.view s → Counts env x F s) :
    Triple env (Pre env) x (fun _ => Pre env) (PreE env) :=
  Triple.mono (Pre.step hp hc) (fun _ h => h) (fun _ _ h => h) (fun _ h => h.1)

theorem manifestOf_pre {dir : Path} {shown : String} : Triple env (Pre env) (manifestOf dir shown) (fun _ => Pre env) (PreE env) :=
  Pre.stepE Pure.manifestOf fun _ h => Counts.manifestOf h

theorem listDir_pre {d : Path} : Triple env (Pre env) (listDir d) (fun _ => Pre env) (PreE env) :=
  Pre.stepE Pure.listDir fun _ _ => Counts.listDir

theorem openPackageFile_pre {dir : Path} {name : String} {limit : Nat} {code : Code} {owner : String} :
    Triple env (Pre env) (openPackageFile dir name limit code owner) (fun _ => Pre env) (PreE env) :=
  Pre.stepE Pure.openPackageFile fun _ _ => Counts.openPackageFile

theorem Pre.failed {s : St} (h : Pre env s) : CntF env (fun _ => True) (fun _ => False) (fun _ => False) s := ⟨h.ended, fun _ => h⟩

theorem givenVersion_pre {m : Manifest} {sub : Path} {shown : String} :
    Triple env (Pre env) (givenVersion env.config m sub shown) (fun _ => Pre env) (CntF env (fun _ => True) (fun _ => False) (fun _ => False)) := by
  unfold givenVersion
  split
  · exact Triple.bind (Pre.step Pure.lenientNpm fun _ h => Counts.lenientNpm h) fun _ =>
      Triple.mono checkVersion_spec (fun _ h => h) (fun _ _ h => h) (fun _ h => h.failed)
  · exact Triple.pure fun _ h => h

theorem endIfRefused_pre {e : Err} :
    Triple env (CntF env (fun _ => True) (fun _ => False) (fun _ => False)) (endIfRefused e) (fun _ => Pre env) (PreE env) :=
  Triple.mono Triple.endIfRefused (fun _ h => h) (fun _ s h => h.1.2 (by simpa using h.2)) (fun _ h => h.1.1)

theorem givenPackages_pre : Triple env (Pre env) givenPackages (fun _ => Pre env) (PreE env) := by
  unfold givenPackages
  apply Triple.bind_cfg
  refine Triple.bind (Triple.forIn (fun _ _ => Pre env) ?_ fun _ _ h => h) fun _ => ?_
  · intro d rest b _
    repeat (first
      | with_reducible refine (Triple.bind manifestOf_pre fun _ => ?_)
      | refine (Triple.bind (Triple.mono givenVersion_pre (fun _ h => h) (fun _ _ h => h) (fun _ h => h.1)) fun _ => ?_)
      | exact Triple.bind_fail fun _ => Pre.ended
      | exact Triple.fail fun _ => Pre.ended
      | tstep)
  · dsimp only
    refine Triple.bind (Triple.forIn (fun _ _ => Pre env) ?_ fun _ _ h => h) fun _ => ?_
    · intro d rest b _
      repeat (first
        | with_reducible refine (Triple.bind (Triple.forIn (fun _ _ => Pre env) ?_ fun _ _ h => h) fun _ => ?_)
        | (intro n rest b _)
        | with_reducible refine (Triple.bind listDir_pre fun _ => ?_)
        | with_reducible refine (Triple.bind endIfRefused_pre fun _ => ?_)
        | refine (Triple.bind (R := fun _ => Pre env) (Triple.tryCatch (R := CntF env (fun _ => True) (fun _ => False) (fun _ => False)) ?_ fun _ => ?_) fun _ => ?_)
        | refine (Triple.bind (Pre.step Pure.manifestOf fun _ h => Counts.manifestOf h) fun _ => ?_)
        | with_reducible refine (Triple.bind givenVersion_pre fun _ => ?_)
        | exact Triple.bind_fail fun _ => Pre.ended
        | exact Triple.fail fun _ => Pre.ended
        | tstep)
    · tdone

theorem checkEntryCopies_pre {dir : Path} {shown : String} {m : Manifest} {gs : List Given} :
    Triple env (Pre env) (checkEntryCopies dir shown m gs) (fun _ => Pre env) (PreE env) := by
  unfold checkEntryCopies
  apply Triple.bind_cfg
  refine Triple.bind (Triple.forIn (fun _ _ => Pre env) ?_ fun _ _ h => h) fun _ => ?_
  · intro g rest b _
    repeat (first
      | with_reducible refine (Triple.bind manifestOf_pre fun _ => ?_)
      | with_reducible refine (Triple.bind openPackageFile_pre fun _ => ?_)
      | exact Triple.bind_fail fun _ => Pre.ended
      | exact Triple.fail fun _ => Pre.ended
      | tstep)
  · tdone

theorem entryTarget_pre {real base : Path} {gs : List Given} : Triple env (Pre env) (entryTarget real base gs) (fun _ => Pre env) (PreE env) := by
  unfold entryTarget
  refine Triple.bind (Pre.stepE Pure.listDirs fun _ _ => Counts.listDirs) fun _ => ?_
  apply Triple.bind_look
  split
  · exact Triple.pure fun _ h => h
  · dsimp only
    refine Triple.bind manifestOf_pre fun mo => ?_
    split
    · exact Triple.bind checkEntryCopies_pre fun _ => Triple.pure fun _ h => h
    · exact Triple.fail fun _ => Pre.ended

/-- The state a run starts from. -/
theorem Pre.empty : Pre env {} :=
  ⟨Tr.empty, ⟨⟨by simp, by simp⟩, ⟨List.nodup_nil, by simp, fun _ => Nat.zero_le _, by simp⟩, rfl⟩, by simp [St.items], by simp, fun _ h => h.elim, fun _ h => h.elim⟩

/-- `load` starts from what was counted before it, with the packages and the root it is given. -/
theorem Pre.load {given : List Given} {broken : List String} {base : Path} {s : St} (h : Pre env s) (hc : s.finished = []) :
    Cnt { env with given, broken, base } (· ∈ s.items) (fun _ => False) (· ∈ s.items) s where
  tr := ⟨h.tr.manifests, h.tr.npm⟩
  going := ⟨h.going.cached, ⟨h.going.sums.nodup, h.going.sums.weight, h.going.sums.within, h.going.sums.over⟩, h.going.refused⟩
  only := fun _ hi => Or.inl hi
  finished := by rw [hc]; exact fun _ h => nomatch h
  started := fun _ h => h.elim
  counted := fun _ h => h

/-- The packages given and the root don't matter before `load`. -/
theorem Pre.given_env {given : List Given} {broken : List String} {base : Path} {s : St} (h : Pre env s) (hc : s.finished = []) :
    Pre { env with given, broken, base } s :=
  have h := h.load (given := given) (broken := broken) (base := base) hc
  ⟨h.tr, h.going, fun _ _ => Or.inl trivial, h.finished, h.started, fun _ h => h.elim⟩

/-- The core of the state a run starts from. -/
def Core.empty : Core := ⟨[], [], .empty, 0, []⟩

/-- Whatever its outcome, a run counts each thing once and is within the limits. -/
theorem main_sums {root : Path} {w : Walk} : Triple env (fun s => Pre env s ∧ At env Core.empty s) (main root w) (fun _ => Sums env) (Sums env) := by
  unfold main
  refine Triple.bind (Triple.mono (Triple.and givenPackages_pre givenPackages_at) (fun _ h => h) (fun _ _ h => h) (fun _ h => h.sums)) fun r => ?_
  dsimp only
  refine Triple.withReader ?_
  apply Triple.bind_look
  have ended : ∀ s, Pre env s ∧ At env Core.empty s → Sums env s := fun _ h => h.1.going.sums
  split
  · rename_i real _
    apply Triple.bind_pure
    apply Triple.bind_look
    split
    · exact Triple.bind_fail ended
    · refine Triple.bind (Triple.mono (baseOf_spec (P := fun s => Pre env s ∧ At env Core.empty s)) (fun _ h => h) (fun _ _ h => h) ended) fun base => ?_
      have hfin : ∀ s : St, s.core = Core.empty → s.finished = [] := fun _ h => congrArg Core.finished h
      refine Triple.bind (R := fun entry s => Pre { env with given := r.1, broken := r.2 } s ∧ s.core = Core.empty)
        (Triple.mono (Triple.and entryTarget_pre (entryTarget_at (κ := Core.empty))) (fun s h => ?_) (fun _ _ h => ⟨h.1, h.2.1.2⟩) (fun _ h => ?_)) fun entry => ?_
      · exact ⟨Pre.given_env h.1 (hfin s h.2.2), ⟨h.2.1.manifests, h.2.1.npm⟩, h.2.2⟩
      · exact ⟨h.sums.nodup, h.sums.weight, h.sums.within, h.sums.over⟩
      · apply Triple.bind_cfg
        refine Triple.bind (R := fun _ => Sums env) (Triple.withReader ?_) fun _ => Triple.pure fun _ h => h
        refine Triple.mono (load_cnt (env := { env with given := entry.2, broken := r.2, base }) (B := fun _ => True) _ entry.1 (fun _ => False) (fun _ => False))
          (fun s h => Pre.given_env (env := { env with given := r.1, broken := r.2 }) h.1 (hfin s h.2)) (fun _ _ h => ?_) (fun _ h => ?_)
        · exact ⟨h.going.sums.nodup, h.going.sums.weight, h.going.sums.within, h.going.sums.over⟩
        · exact ⟨h.sums.nodup, h.sums.weight, h.sums.within, h.sums.over⟩
  · intro s hs
    rw [go_bind]
    exact ended s hs

end Cnt

theorem runIn_sums (t : Tree) (c : Config) (root : Path) (w : Walk) : Sums { tree := t, config := c } (runIn t c root w).2 :=
  Triple.final main_sums ⟨Pre.empty, Tr.empty, rfl⟩

/--
**At most 16 MiB of texts** (by default) are read in a build, whatever its
outcome (R4, §13.3): those counted, each once, with the bytes of their files
(`runIn_sums`), and a text is counted before it is read (`Counts.openFile`).
-/
theorem texts_le (t : Tree) (c : Config) (root : Path) (w : Walk) (p : Path) : together (runIn t c root w).2.counted (.text p) ≤ c.limits.texts :=
  (runIn_sums t c root w).within (.text p)

/-- **At most 1,048,576 entries** (by default) of directories are listed to look names up in (R4, §13.3). -/
theorem entries_le (t : Tree) (c : Config) (root : Path) (w : Walk) (d : Path) : together (runIn t c root w).2.counted (.dir d) ≤ c.limits.dirEntries :=
  (runIn_sums t c root w).within (.dir d)

end Haus.Packages
