import Haus.Compiled.Proofs.Resolved

/-!
# Kinds found once (rules.md §6.1, §6.4)

`kindOf` finds the kind of every node of an expression, and those of a
function's body at its first call only. `kindOf_ok`: what it gives is a kind
for every node by the rules of `nodeKind`, and so has every function whose
kinds are known (`FileOk`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Bodies -/

/-- The fraction-free number literal at a place. -/
def NumAt (body : Array RNode) (a : Nat) : Prop := ∃ d, body[a]! = .num d ∧ d.frac = false

/-- The literal that `*`, `div` and `mod` ask for. -/
def BinRead (body : Array RNode) (op : BinOp) (a b : Nat) : Prop :=
  match op with
  | .mul => NumAt body a ∨ NumAt body b
  | .div | .mod => ∃ d, body[b]! = .num d ∧ d.frac = false ∧ d.neg = false ∧ 0 < d.digits
  | _ => True

/-- What a node names is there: `m` slots, the first `nf` functions, the strings and sets of the file. -/
def RNode.WF (D : FileSt) (nf m : Nat) (body : Array RNode) : RNode → Prop
  | .str i => ∃ s, D.strs[i]? = some (s, s.length)
  | .slot i | .name i | .has i => i < m
  | .dflt i d j => i < m ∧ ∀ s, d = .str s → D.strs[j]? = some (s, s.length)
  | .call f as => f < nf ∧ ∃ F, D.fns[f]? = some F ∧ as.size = F.arity
  | .bin op a b => BinRead body op a b
  | .set _ ls i => HasSet D ls i
  | _ => True

structure BodyWF (D : FileSt) (nf m : Nat) (body : Array RNode) : Prop where
  tree : Tree body
  node : ∀ i, i < body.size → body[i]!.WF D nf m body

theorem BodyWF.mono {D D' : FileSt} {nf m : Nat} {body : Array RNode} (h : FileLe D D') (hD : TabsOk D')
    (hb : BodyWF D nf m body) : BodyWF D' nf m body := by
  refine ⟨hb.tree, fun i hi => ?_⟩
  have := hb.node i hi
  cases hn : body[i]! <;> rw [hn] at this <;> simp only [RNode.WF] at this ⊢ <;> try exact this
  · obtain ⟨s, hs⟩ := this; exact ⟨s, h.strs _ _ hs⟩
  · exact ⟨this.1, fun s hs => h.strs _ _ (this.2 s hs)⟩
  · obtain ⟨h1, F, h2, h3⟩ := this
    obtain ⟨F', h4, _, h5, _⟩ := h.fns _ _ h2
    exact ⟨h1, F', h4, by rw [h5]; exact h3⟩
  · exact this.mono h hD

/-- A resolved expression names only what is there. -/
theorem BodyWF.of_reads {sc : Scope} {D : FileSt} {e : Exp} {body : Array RNode} {nf m : Nat} (hs : body.size = e.size)
    (ht : Tree body) (hr : ∀ i, i < e.size → Reads sc D e e[i]! body[i]!)
    (h1 : ∀ (x : String) i, sc.slots[x]? = some i → i < m) (h2 : ∀ (f : String) i, sc.fns[f]? = some i → i < nf) :
    BodyWF D nf m body := by
  refine ⟨ht, fun i hi => ?_⟩
  have h := hr i (by omega)
  have num : ∀ a d, a ∈ body[i]!.kids → e[a]! = .num d → body[a]! = .num d := by
    intro a d ha hd
    have := hr a (by have := (ht.kids i hi a ha).1; omega)
    rw [hd] at this
    cases hb : body[a]! <;> rw [hb] at this <;> simp only [Reads] at this
    rw [this]
  cases he : e[i]! <;> cases hb : body[i]! <;> rw [he, hb] at h <;> simp only [Reads] at h <;> simp only [RNode.WF]
  · exact ⟨_, h⟩
  · exact h1 _ _ h
  · exact h1 _ _ h
  · refine ⟨h1 _ _ h.1, fun s hs => h.2.2.1 s (by rw [h.2.1]; exact hs)⟩
  · obtain ⟨_, a, x, _, _, h⟩ := h; exact h1 _ _ h
  · obtain ⟨rfl, h3, F, h4, h5⟩ := h; exact ⟨h2 _ _ h3, F, h4, h5⟩
  · obtain ⟨rfl, rfl, rfl, h⟩ := h
    rename_i op a b
    have ha : a ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
    have hb' : b ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
    cases op <;> simp only [BinWritten, BinRead, Exp.NumAt, NumAt] at h ⊢
    · rcases h with ⟨d, h, h'⟩ | ⟨d, h, h'⟩
      · exact .inl ⟨d, num _ _ ha h, h'⟩
      · exact .inr ⟨d, num _ _ hb' h, h'⟩
    all_goals obtain ⟨d, h, h'⟩ := h; exact ⟨d, num _ _ hb' h, h'⟩
  · obtain ⟨_, rfl, h⟩ := h; exact h

/-! ## The kinds of a body -/

/-- A node's kind rests on its parts only. -/
theorem nodeKind_congr {slots : Array Slot} {body : Array RNode} {ks ks' : Array Kind} {call : Kind} {n : RNode}
    (h : ∀ a ∈ n.kids, ks'[a]! = ks[a]!) : nodeKind slots body ks' call n = nodeKind slots body ks call n := by
  cases n with
  | call f as =>
    have same : (as.all fun a => ks'[a]! != .frac) = as.all fun a => ks[a]! != .frac := by
      rw [← Array.all_toList, ← Array.all_toList]
      apply Bool.eq_iff_iff.mpr
      simp only [List.all_eq_true]
      exact ⟨fun H a ha => by rw [← h a ha]; exact H a ha, fun H a ha => by rw [h a ha]; exact H a ha⟩
    simp only [nodeKind, same]
  | _ =>
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h <;>
      simp only [nodeKind, h]

/-- The literals a node frees are parts of it. -/
theorem nodeKind_free {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {call : Kind} {n : RNode} {k : Kind} {fs : List Nat}
    (h : nodeKind slots body ks call n = .ok (k, fs)) : ∀ j ∈ fs, j ∈ n.kids := by
  have given : ∀ {b : Bool} {r : String} {k' : Kind} {fs' : List Nat},
      (if b then Except.ok (k', fs') else Except.error r : Except String (Kind × List Nat)) = .ok (k, fs) → fs = fs' := by
    intro b r k' fs' h
    cases b
    · cases h
    · cases h; rfl
  have nil : fs = [] → ∀ j ∈ fs, j ∈ n.kids := by rintro rfl j hj; cases hj
  cases n with
  | num _ | str _ | name _ | paren _ => simp only [nodeKind] at h; cases h; exact nil rfl
  | slot _ | has _ | dflt _ _ _ | len _ | neg _ | not _ | bin _ _ _ | and _ _ | or _ _ | set _ _ _ | call _ _ => exact nil (given h)
  | ite c a b =>
    simp only [nodeKind] at h
    split at h
    · cases h
    · exact nil (given h)
  | cmp o a b =>
    simp only [nodeKind] at h
    split at h
    · cases h; exact nil rfl
    · exact nil (given h)
    · exact nil (given h)
    · rw [given h]; simp [RNode.kids]
    · rw [given h]; simp [RNode.kids]
    · cases h
  | range a lo hi =>
    simp only [nodeKind] at h
    split at h
    · exact nil (given h)
    · rw [given h]; intro j hj; simp only [RNode.kids]; exact List.mem_cons_of_mem _ hj
    · cases h

/-- The kind of the node `i` is right, given those before it; a call has the kinds its function was called with first. -/
def KindNode (D : FileSt) (slots : Array Slot) (body : Array RNode) (ks : Array Kind) (free : Array Bool) (i : Nat) : Prop :=
  ∃ call fs, nodeKind slots body ks call body[i]! = .ok (ks[i]!, fs) ∧ (∀ j ∈ fs, free[j]! = true) ∧
    ∀ f as, body[i]! = .call f as → ∃ F, D.fns[f]? = some F ∧ F.kinds = some (as.map (ks[·]!), call)

/-- The kinds of the first `m` nodes of a body, and which of them are literals of any size (rules.md §6.6). -/
structure KindedTo (D : FileSt) (slots : Array Slot) (body : Array RNode) (ks : Array Kind) (free : Array Bool) (m : Nat) : Prop where
  size : ks.size = m
  fsize : free.size = body.size
  node : ∀ i, i < m → KindNode D slots body ks free i
  free : ∀ j, free[j]! = true → ∃ i, i < m ∧ ∃ call k fs, nodeKind slots body ks call body[i]! = .ok (k, fs) ∧ j ∈ fs

theorem KindedTo.mono {D D' : FileSt} {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {free : Array Bool} {m : Nat}
    (h : FileLe D D') (hk : KindedTo D slots body ks free m) : KindedTo D' slots body ks free m := by
  refine ⟨hk.size, hk.fsize, fun i hi => ?_, hk.free⟩
  obtain ⟨c, fs, h1, h2, h3⟩ := hk.node i hi
  refine ⟨c, fs, h1, h2, fun f as hf => ?_⟩
  obtain ⟨F, h4, h5⟩ := h3 f as hf
  obtain ⟨F', h6, _, _, h7⟩ := h.fns f F h4
  exact ⟨F', h6, (h7 _ h5).1⟩

theorem mark_free (fs : List Nat) : ∀ (free : Array Bool) (j : Nat), (∀ a ∈ fs, a < free.size) →
    ((fs.foldl (fun f a => f.set! a true) free)[j]! = true ↔ free[j]! = true ∨ j ∈ fs) := by
  induction fs with
  | nil => intro free j _; simp
  | cons a fs ih =>
    intro free j h
    rw [List.foldl_cons, ih _ _ (fun b hb => by simpa using h b (List.mem_cons_of_mem _ hb))]
    by_cases ha : a = j
    · subst ha; rw [getElem!_set_eq (h a List.mem_cons_self)]; simp
    · rw [getElem!_set_ne ha]; simp [Ne.symm ha]

theorem mark_size (fs : List Nat) : ∀ (free : Array Bool), (fs.foldl (fun f a => f.set! a true) free).size = free.size := by
  induction fs with
  | nil => intro _; rfl
  | cons a fs ih => intro free; rw [List.foldl_cons, ih]; simp

theorem KindedTo.push {D : FileSt} {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {free : Array Bool} {m : Nat}
    (ht : Tree body) (hm : m < body.size) (hk : KindedTo D slots body ks free m) {call k : Kind} {fs : List Nat}
    (h : nodeKind slots body ks call body[m]! = .ok (k, fs))
    (hc : ∀ f as, body[m]! = .call f as → ∃ F, D.fns[f]? = some F ∧ F.kinds = some (as.map (ks[·]!), call)) :
    KindedTo D slots body (ks.push k) (fs.foldl (fun f a => f.set! a true) free) (m + 1) := by
  have old : ∀ a, a < m → (ks.push k)[a]! = ks[a]! := fun a ha => getElem!_push_lt (by rw [hk.size]; exact ha)
  have cong : ∀ i, i ≤ m → ∀ call, nodeKind slots body (ks.push k) call body[i]! = nodeKind slots body ks call body[i]! :=
    fun i hi call => nodeKind_congr fun a ha => old a (by have := (ht.kids i (by omega) a ha).1; omega)
  have hfs : ∀ a ∈ fs, a < free.size := fun a ha => by
    have := (ht.kids m hm a (nodeKind_free h a ha)).1; rw [hk.fsize]; omega
  have hmap : ∀ i, i ≤ m → ∀ f as, body[i]! = .call f as → as.map ((ks.push k)[·]!) = as.map (ks[·]!) := by
    intro i hi f as hf
    refine Array.map_congr_left fun a ha => old a ?_
    have := (ht.kids i (by omega) a (by rw [hf]; simpa [RNode.kids] using ha)).1; omega
  refine ⟨by simp [hk.size], by rw [mark_size]; exact hk.fsize, fun i hi => ?_, fun j hj => ?_⟩
  · by_cases him : i = m
    · subst him
      refine ⟨call, fs, ?_, fun j hj => (mark_free _ _ _ hfs).mpr (.inr hj), fun f as hf => ?_⟩
      · rw [cong i (Nat.le_refl _), h, ← hk.size, getElem!_push_eq]
      · obtain ⟨F, h1, h2⟩ := hc f as hf
        exact ⟨F, h1, by rw [hmap i (Nat.le_refl _) f as hf]; exact h2⟩
    · obtain ⟨c, fs', h1, h2, h3⟩ := hk.node i (by omega)
      refine ⟨c, fs', by rw [cong i (by omega), h1, old i (by omega)], fun j hj => (mark_free _ _ _ hfs).mpr (.inl (h2 j hj)),
        fun f as hf => ?_⟩
      obtain ⟨F, h4, h5⟩ := h3 f as hf
      exact ⟨F, h4, by rw [hmap i (by omega) f as hf]; exact h5⟩
  · rcases (mark_free _ _ _ hfs).mp hj with hj | hj
    · obtain ⟨i, hi, c, k', fs', h1, h2⟩ := hk.free j hj
      exact ⟨i, by omega, c, k', fs', by rw [cong i (by omega)]; exact h1, h2⟩
    · exact ⟨m, by omega, call, k, fs, by rw [cong m (Nat.le_refl _)]; exact h, hj⟩

/-! ## A file -/

/-- The slots of a function's body: its parameters, by their kinds. -/
def kindSlots (ps : Array Kind) : Array Slot := ps.map fun kind => { name := "", kind }

/-- What the tables of a file and its functions always hold. -/
structure FileOk (D : FileSt) : Prop where
  tabs : TabsOk D
  /-- A function's body calls only functions before it. -/
  wf : ∀ (f : Nat) F, D.fns[f]? = some F → BodyWF D f F.arity F.body
  kinded : ∀ (f : Nat) F ps r, D.fns[f]? = some F → F.kinds = some (ps, r) → ps.size = F.arity ∧
    ∃ ks, KindedTo D (kindSlots ps) F.body ks F.free F.body.size ∧ ks[F.body.size - 1]! = r

theorem FileOk.same {D D' : FileSt} (h : FileOk D) (ht : TabsOk D') (hl : FileLe D D') (hs : FnsSame D D') : FileOk D' := by
  have back : ∀ (f : Nat) F', D'.fns[f]? = some F' → ∃ F, D.fns[f]? = some F ∧ F'.core = F.core := by
    intro f F' hF
    have := hs f
    rw [hF] at this
    cases hF' : D.fns[f]? with
    | none => rw [hF'] at this; cases this
    | some F => rw [hF'] at this; simp only [Option.map_some, Option.some.injEq] at this; exact ⟨F, rfl, this⟩
  refine ⟨ht, fun f F' hF => ?_, fun f F' ps r hF hk => ?_⟩
  · obtain ⟨F, h1, h2⟩ := back f F' hF
    simp only [Fn.core, Prod.mk.injEq] at h2
    rw [h2.1, h2.2.1]
    exact (h.wf f F h1).mono hl ht
  · obtain ⟨F, h1, h2⟩ := back f F' hF
    simp only [Fn.core, Prod.mk.injEq] at h2
    rw [h2.1, h2.2.1, h2.2.2.1]
    rw [h2.2.2.2] at hk
    obtain ⟨h3, ks, h4, h5⟩ := h.kinded f F ps r h1 hk
    exact ⟨h3, ks, h4.mono hl, h5⟩

/-! ## The loop -/

/-- The frames of `kindLoop`: of the expression at the bottom, and of functions, each called by the one below it. -/
inductive KFrames (D : FileSt) (body : Array RNode) (slots : Array Slot) : List KFrame → Prop
  | top {fr : KFrame} : fr.fn = none → fr.body = body → fr.slots = slots →
      KindedTo D fr.slots fr.body fr.kinds fr.free fr.at_ → fr.at_ ≤ fr.body.size → KFrames D body slots [fr]
  | call {fr : KFrame} {rest : List KFrame} {f : Nat} {F : Fn} {ps : Array Kind} : fr.fn = some f → D.fns[f]? = some F →
      F.kinds = none → fr.body = F.body → fr.slots = kindSlots ps → ps.size = F.arity →
      KindedTo D fr.slots fr.body fr.kinds fr.free fr.at_ → fr.at_ ≤ fr.body.size → (∀ fr' ∈ rest, ∀ g, fr'.fn = some g → f < g) →
      KFrames D body slots rest → KFrames D body slots (fr :: rest)

theorem next_ok {fr fr' : KFrame} {unit off : Nat} {call : Kind} {n : RNode} {t t' : LoadSt FileSt}
    (h : fr.next unit off call n t = .ok fr' t') : t' = t ∧ ∃ k fs, nodeKind fr.slots fr.body fr.kinds call n = .ok (k, fs) ∧
      fr' = { fr with at_ := fr.at_ + 1, kinds := fr.kinds.push k, free := fs.foldl (fun f a => f.set! a true) fr.free } := by
  unfold KFrame.next at h
  dsimp only at h
  cases hk : nodeKind fr.slots fr.body fr.kinds call n with
  | error e => rw [hk] at h; cases h
  | ok r => obtain ⟨k, fs⟩ := r; rw [hk] at h; obtain ⟨rfl, rfl⟩ := pure_ok h; exact ⟨rfl, k, fs, rfl, rfl⟩

theorem call?_some {n : RNode} {f : Nat} {as : Array Nat} (h : n.call? = some (f, as)) : n = .call f as := by
  cases n <;> simp only [RNode.call?, reduceCtorEq, Option.some.injEq, Prod.mk.injEq] at h
  rw [h.1, h.2]

/-- What a run of the loop gives, and what it changes: only the kinds of functions that had none. -/
def KindsFound (body : Array RNode) (slots : Array Slot) (D D' : FileSt) (res : Kind × Array Bool) : Prop :=
  FileOk D' ∧ FileLe D D' ∧ D'.fns.size = D.fns.size ∧ ∃ ks, KindedTo D' slots body ks res.2 body.size ∧ ks[body.size - 1]! = res.1

/-- The tables with the kinds of one function found. -/
def FileSt.withKinds (D : FileSt) (f : Nat) (ps : Array Kind) (r : Kind) (free : Array Bool) : FileSt :=
  { D with fns := D.fns.modify f fun F => { F with kinds := some (ps, r), free } }

theorem withKinds_get {D : FileSt} {f : Nat} {ps : Array Kind} {r : Kind} {free : Array Bool} (g : Nat) :
    (D.withKinds f ps r free).fns[g]? = if f = g then (D.fns[g]?).map fun F => { F with kinds := some (ps, r), free } else D.fns[g]? := by
  simp only [FileSt.withKinds, Array.getElem?_modify]

theorem withKinds_ok {D : FileSt} (hD : FileOk D) {f : Nat} {F : Fn} (hF : D.fns[f]? = some F) (hk : F.kinds = none)
    {ps ks : Array Kind} {r : Kind} {free : Array Bool} (hs : ps.size = F.arity)
    (h : KindedTo D (kindSlots ps) F.body ks free F.body.size) (hr : ks[F.body.size - 1]! = r) :
    FileOk (D.withKinds f ps r free) ∧ FileLe D (D.withKinds f ps r free) := by
  have hle : FileLe D (D.withKinds f ps r free) := by
    refine ⟨fun _ _ h => h, fun _ _ h => h, fun _ _ h => h, by simp [FileSt.withKinds], fun g G hG => ?_⟩
    rw [withKinds_get]
    split
    · next he =>
      subst he
      rw [hF] at hG; cases hG
      rw [hF]
      exact ⟨_, rfl, rfl, rfl, fun k hk' => by rw [hk] at hk'; cases hk'⟩
    · exact ⟨G, hG, rfl, rfl, fun _ h => ⟨h, rfl⟩⟩
  have ht : TabsOk (D.withKinds f ps r free) := hD.tabs.congr rfl rfl rfl rfl
  refine ⟨⟨ht, fun g G hG => ?_, fun g G ps' r' hG hk' => ?_⟩, hle⟩
  · rw [withKinds_get] at hG
    split at hG
    · next he =>
      subst he
      rw [hF] at hG; cases hG
      exact (hD.wf _ F hF).mono hle ht
    · exact (hD.wf g G hG).mono hle ht
  · rw [withKinds_get] at hG
    split at hG
    · next he =>
      subst he
      rw [hF] at hG; cases hG
      cases hk'
      exact ⟨hs, ks, h.mono hle, hr⟩
    · obtain ⟨h1, ks', h2, h3⟩ := hD.kinded g G ps' r' hG hk'
      exact ⟨h1, ks', h2.mono hle, h3⟩

/-- The frame on top goes one node on. -/
theorem KFrames.step {D : FileSt} {body : Array RNode} {slots : Array Slot} {fr fr' : KFrame} {rest : List KFrame}
    (h : KFrames D body slots (fr :: rest)) (h1 : fr'.fn = fr.fn) (h2 : fr'.body = fr.body) (h3 : fr'.slots = fr.slots)
    (h4 : KindedTo D fr'.slots fr'.body fr'.kinds fr'.free fr'.at_) (h5 : fr'.at_ ≤ fr'.body.size) :
    KFrames D body slots (fr' :: rest) := by
  cases h with
  | top a b c d e => exact .top (h1.trans a) (h2.trans b) (h3.trans c) h4 h5
  | call a b c d e f g i j k => exact .call (h1.trans a) b c (h2.trans d) (h3.trans e) f h4 h5 j k

theorem KFrames.head {D : FileSt} {body : Array RNode} {slots : Array Slot} {fr : KFrame} {rest : List KFrame}
    (h : KFrames D body slots (fr :: rest)) : KindedTo D fr.slots fr.body fr.kinds fr.free fr.at_ ∧ fr.at_ ≤ fr.body.size := by
  cases h with
  | top a b c d e => exact ⟨d, e⟩
  | call a b c d e f g i j k => exact ⟨g, i⟩

/-- Frames of other functions are as they were when the kinds of `f` are found. -/
theorem KFrames.withKinds {D : FileSt} {body : Array RNode} {slots : Array Slot} {frs : List KFrame} (h : KFrames D body slots frs)
    {f : Nat} {ps : Array Kind} {r : Kind} {free : Array Bool} (hle : FileLe D (D.withKinds f ps r free))
    (hf : ∀ fr ∈ frs, ∀ g, fr.fn = some g → f < g) : KFrames (D.withKinds f ps r free) body slots frs := by
  induction h with
  | top a b c d e => exact .top a b c (d.mono hle) e
  | @call fr rest g G ps' a b c d e i j k l _ ih =>
    have hg := hf fr List.mem_cons_self g a
    refine .call a ?_ c d e i (j.mono hle) k l (ih fun fr' h => hf fr' (List.mem_cons_of_mem _ h))
    rw [withKinds_get, ite_eq_right (by omega)]; exact b

theorem getElem!_of_getElem? {α : Type} [Inhabited α] {a : Array α} {i : Nat} {x : α} (h : a[i]? = some x) : a[i]! = x := by
  rw [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, h]; rfl

theorem kindLoop_ok {body : Array RNode} {slots : Array Slot} {unit off nf ns : Nat} : ∀ (m : Nat) {frs : List KFrame}
    {res : Kind × Array Bool} {t t' : LoadSt FileSt}, FileOk t.data → BodyWF t.data nf ns body → nf ≤ t.data.fns.size →
    KFrames t.data body slots frs → kindLoop unit off m frs t = .ok res t' → KindsFound body slots t.data t'.data res := by
  intro m
  induction m with
  | zero => intro frs res t t' _ _ _ _ h; unfold kindLoop at h; cases h
  | succ m ih =>
    intro frs res t t' hD hb hnf hfr h
    cases frs with
    | nil => cases hfr
    | cons fr rest =>
      obtain ⟨hk, hat⟩ := hfr.head
      unfold kindLoop at h
      obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      clear h
      have e1 := tick_ok h1
      clear h1
      rw [← e1] at hD hb hnf hfr hk ⊢
      clear e1 t
      -- The body of the frame on top.
      have hwf : ∃ nf ns, BodyWF t1.data nf ns fr.body ∧ nf ≤ t1.data.fns.size ∧ ∀ g, fr.fn = some g → nf = g := by
        cases hfr with
        | top a b c d e => exact ⟨nf, ns, by rw [b]; exact hb, hnf, fun g hg => by rw [a] at hg; cases hg⟩
        | @call _ _ f F ps a b c d e i j k l _ =>
          exact ⟨f, F.arity, by rw [d]; exact hD.wf f F b, Nat.le_of_lt (Array.getElem?_eq_some_iff.mp b).1,
            fun g hg => by rw [a] at hg; cases hg; rfl⟩
      obtain ⟨nf', ns', hwf, hnf', hfn⟩ := hwf
      -- One node more on the frame on top, then the loop again.
      have go : ∀ {call : Kind} {t2 : LoadSt FileSt}, t2.data = t1.data → fr.at_ < fr.body.size →
          (∀ f as, fr.body[fr.at_]! = .call f as → ∃ F, t1.data.fns[f]? = some F ∧ F.kinds = some (as.map (fr.kinds[·]!), call)) →
          (fr.next unit off call fr.body[fr.at_]! >>= fun fr => kindLoop unit off m (fr :: rest)) t2 = .ok res t' →
          KindsFound body slots t1.data t'.data res := by
        intro call t2 e2 hlt hc h
        obtain ⟨fr', t3, h3, h4⟩ := bind_ok h
        obtain ⟨rfl, k, fs, h5, rfl⟩ := next_ok h3
        rw [← e2] at hD hb hnf hfr hk hc ⊢
        refine ih hD hb hnf (hfr.step (fr' := { fr with at_ := fr.at_ + 1, kinds := fr.kinds.push k, free := fs.foldl (fun f a => f.set! a true) fr.free }) rfl rfl rfl ?_ hlt) h4
        exact hk.push hwf.tree hlt h5 hc
      split at h2
      · next hlt =>
        have hn : fr.body[fr.at_]! = fr.body[fr.at_] := by simp [hlt]
        rw [← hn] at h2
        have hnode := hwf.node fr.at_ hlt
        cases hcall : fr.body[fr.at_]!.call? with
        | some fa =>
          obtain ⟨f, as⟩ := fa
          have hc := call?_some hcall
          rw [hcall] at h2
          rw [hc] at hnode
          obtain ⟨hfl, F, hF, hsz⟩ := hnode
          obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
          obtain ⟨a, t3, h5, h6⟩ := bind_ok h4
          obtain ⟨rfl, rfl⟩ := get_ok h5
          have e2 := tick_ok h3
          rw [e2] at h6
          rw [getElem!_of_getElem? hF] at h6
          dsimp only at h6
          cases hkd : F.kinds with
          | some pr =>
            obtain ⟨ps, r⟩ := pr
            rw [hkd] at h6
            obtain ⟨h7, h8⟩ := guard_ok h6
            have hps : ps = as.map (fr.kinds[·]!) := by simpa using h7
            exact go e2 hlt (fun f' as' h => by rw [hc] at h; cases h; exact ⟨F, hF, by rw [hkd, hps]⟩) h8
          | none =>
            rw [hkd] at h6
            rw [← e2] at hD hb hnf hfr hF ⊢
            refine ih hD hb hnf (.call (f := f) (F := F) (ps := as.map (fr.kinds[·]!)) rfl hF hkd rfl rfl (by simpa using hsz) ?_
              (Nat.zero_le _) ?_ hfr) h6
            · refine ⟨rfl, by simp, fun i hi => absurd hi (Nat.not_lt_zero i), fun j hj => ?_⟩
              simp [Array.getElem!_eq_getD, Array.getD] at hj
            · intro fr' hfr' g hg
              rcases List.mem_cons.mp hfr' with rfl | hfr'
              · rw [← hfn g hg]; exact hfl
              · cases hfr with
                | top => cases hfr'
                | @call _ _ f0 _ _ a b c d e i j k l _ =>
                  have := l fr' hfr' g hg
                  have := hfn f0 a
                  omega
        | none =>
          rw [hcall] at h2
          obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
          exact go (tick_ok h3) hlt (fun f as h => by rw [h] at hcall; cases hcall) h4
      · next hge =>
        have hat' : fr.at_ = fr.body.size := by omega
        rw [hat'] at hk
        have hback : fr.kinds.back! = fr.kinds[fr.body.size - 1]! := by rw [back!_eq, hk.size]
        cases hfr with
        | top a b c d e =>
          dsimp only at h2
          rw [a] at h2
          obtain ⟨rfl, rfl⟩ := pure_ok h2
          rw [b, c] at hk
          exact ⟨hD, .refl _, rfl, fr.kinds, hk, by rw [hback, b]⟩
        | @call _ _ f F ps a b c d e i j k l hrest =>
          dsimp only at h2
          rw [a] at h2
          obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
          have e2 := modify_ok h3
          have hps : fr.slots.map (·.kind) = ps := by
            rw [e, kindSlots, Array.map_map]; exact Array.map_id _
          have e3 : t2.data = t1.data.withKinds f ps fr.kinds.back! fr.free := by rw [e2, hps]; rfl
          rw [e, d] at hk
          obtain ⟨g1, g2⟩ := withKinds_ok hD b c i hk rfl
          rw [d] at hback
          rw [← hback] at g1 g2
          rw [← e3] at g1 g2
          obtain ⟨r1, r2, r3, r4⟩ := ih g1 (hb.mono g2 g1.tabs) (Nat.le_trans hnf g2.size)
            (by rw [e3] at g2 ⊢; exact hrest.withKinds g2 l) h4
          exact ⟨r1, g2.trans r2, by rw [r3, e3]; simp [FileSt.withKinds], r4⟩

/--
**Kinds** (rules.md §6.1, §6.4): the kind that `kindOf` gives is that of the
expression by the rules for each node, a call's being that of the function's
body, found once.
-/
theorem kindOf_ok {body : Array RNode} {slots : Array Slot} {unit off ns : Nat} {k : Kind} {free : Array Bool} {t t' : LoadSt FileSt}
    (hD : FileOk t.data) (hb : BodyWF t.data t.data.fns.size ns body) (h : kindOf body slots unit off t = .ok (k, free) t') :
    KindsFound body slots t.data t'.data (k, free) := by
  unfold kindOf at h
  obtain ⟨a, t1, h0, h1⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := get_ok h0
  refine kindLoop_ok _ hD hb (Nat.le_refl _) (.top rfl rfl rfl ?_ (Nat.zero_le _)) h1
  refine ⟨rfl, by simp, fun i hi => absurd hi (Nat.not_lt_zero i), fun j hj => ?_⟩
  simp [Array.getElem!_eq_getD, Array.getD] at hj

end Haus.Compiled
