import Haus.Compiled.Types
import Haus.Compiled.Proofs.Loop
import Haus.Compiled.Proofs.Reading

/-!
# Names, and the nodes of the types (core §14)

What `declare` and `resolve` give: every definition is one of a type of a
file, and the nodes of its body are a contiguous range, each with its parts
before it in the range (`Resolved.Good`). Both take a constant number of
steps for each definition, parameter, node, member and argument written.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

variable {σ : Type}

/-! ## What a file's types weigh -/

def TypeDef.weight (td : TypeDef) : Nat := td.params.size + weightOf td.body

/-- What a definition's types take to go through: the definition, and the parameters and nodes of a type. -/
def Def.typeWeight : Def → Nat
  | .type td => 1 + td.weight
  | _ => 1

def Import.weight (i : Import) : Nat := 1 + i.names.size

/-- What the types of a file take to go through. -/
def File.typeWeight (f : File) : Nat := 1 + (f.defs.toList.map Def.typeWeight).sum + (f.imports.toList.map Import.weight).sum + f.unknownAttrs.size

def typeWeight (units : List SUnit) : Nat := (units.map fun u => u.file.typeWeight).sum

/-- What the type of a definition takes to go through. -/
def TDef.weight (units : Array SUnit) (d : TDef) : Nat := match sourceOf units d with
  | some td => 1 + td.weight
  | none => 1

theorem weightOf_pos {ts : Array TNode} : ts.size ≤ weightOf ts := by
  have : ∀ l : List TNode, l.length ≤ (l.map TNode.weight).sum := by
    intro l; induction l with
    | nil => simp
    | cons n l ih => have : 1 ≤ n.weight := by cases n <;> simp only [TNode.weight] <;> omega
                     simp; omega
  simpa [weightOf] using this ts.toList

/-! ## Names -/

/-- Names of definitions are names of ones that are there. -/
def InScope (n : Nat) (names : Std.HashMap String Named) : Prop := ∀ (x : String) (e : Nat), names[x]? = some (Named.defn e) → e < n

theorem InScope.empty (n : Nat) : InScope n {} := fun x e h => by simp at h
theorem InScope.mono {n m : Nat} {names : Std.HashMap String Named} (h : InScope n names) (hm : n ≤ m) : InScope m names := fun x e he => Nat.lt_of_lt_of_le (h x e he) hm
theorem InScope.insert {n : Nat} {names : Std.HashMap String Named} (h : InScope n names) {x : String} {v : Named} (hv : ∀ e, v = Named.defn e → e < n) : InScope n (names.insert x v) := fun y e he => by
  rw [Std.HashMap.getElem?_insert] at he
  split at he
  · exact hv e (Option.some.inj he)
  · exact h y e he

/-- A definition is one of a type of a file, as the parser gives it. -/
def Sourced (units : Array SUnit) (d : TDef) : Prop := ∃ td, sourceOf units d = some td ∧ td.params.size = d.arity ∧ IsBody td.body

def weightIn (units : Array SUnit) (defs : Array TDef) : Nat := (defs.toList.map (TDef.weight units)).sum

/-- The parameters of `defs` are numbered below `n`, and there are no more than what the definitions take to go through. -/
def Based (units : Array SUnit) (defs : Array TDef) (n : Nat) : Prop := (∀ d ∈ defs, d.paramBase + d.arity ≤ n) ∧ n ≤ weightIn units defs

structure DeclSt.Ok (units : Array SUnit) (st : DeclSt) : Prop where
  names : InScope st.defs.size st.names
  defs : ∀ d ∈ st.defs, Sourced units d
  based : Based units st.defs st.paramBase

theorem checkParams_takes (u k off : Nat) : ∀ (ps : List String) (seen : Std.HashSet String), StepsLe (checkParams u k off ps seen : M σ Unit) ps.length (fun _ => True)
  | [], _ => .pure trivial
  | p :: ps, seen => by
    unfold checkParams
    refine (StepsLe.tick (m := ps.length) ?_).le (by simp; omega)
    split
    · exact .throw nofun
    · exact checkParams_takes u k off ps _

theorem declareType_takes {units : Array SUnit} {u k : Nat} {id : String} {d : TypeDef} (hs : units[u]!.file.defs[k]! = .type d) (hb : IsBody d.body) {st : DeclSt} (h : st.Ok units) :
    StepsLe (declareType u k id d st : M σ DeclSt) d.params.size fun st' => st'.Ok units ∧ weightIn units st'.defs = weightIn units st.defs + (1 + d.weight) ∧ st.defs.size ≤ st'.defs.size := by
  unfold declareType
  split
  · exact .throw nofun
  split
  · exact .throw nofun
  · refine ((checkParams_takes u k d.off d.params.toList {}).bind (m := 0) fun _ _ => .pure ?_).le (by simp)
    dsimp only
    refine ⟨⟨?_, ?_, fun x hx => ?_, ?_⟩, ?_, by simp⟩
    · exact InScope.insert (h.names.mono (by simp)) fun e he => by cases he; simp
    · intro x hx
      rcases Array.mem_push.mp hx with hx | rfl
      · exact h.defs x hx
      · exact ⟨d, by simp only [sourceOf, hs], rfl, hb⟩
    · rcases Array.mem_push.mp hx with hx | rfl
      · have := h.based.1 x hx; dsimp only; omega
      · exact Nat.le_refl _
    · have := h.based.2
      simp only [weightIn, Array.toList_push, List.map_append, List.sum_append, List.map_cons, List.sum_cons, TDef.weight, sourceOf, hs, TypeDef.weight] at *
      omega
    · simp [weightIn, TDef.weight, sourceOf, hs]

theorem declareDefs_takes {units : Array SUnit} {u : Nat} {unit : SUnit} (hu : units[u]! = unit) (hp : unit.file.Parsed) : ∀ (ds : List Def) (k : Nat) (st : DeclSt),
    unit.file.defs.toList.drop k = ds → st.Ok units → StepsLe (declareDefs u unit ds k st : M σ DeclSt) (ds.map Def.typeWeight).sum fun st' =>
      st'.Ok units ∧ weightIn units st'.defs ≤ weightIn units st.defs + (ds.map Def.typeWeight).sum ∧ st.defs.size ≤ st'.defs.size
  | [], _, _, _, h => .pure ⟨h, by simp, Nat.le_refl _⟩
  | d :: ds, k, st, hd, h => by
    have hd' : unit.file.defs.toList.drop (k + 1) = ds := by rw [← List.drop_drop, hd]; rfl
    have hk : unit.file.defs[k]! = d := by
      have : unit.file.defs.toList[k]? = some d := by rw [← List.head?_drop, hd]; rfl
      rw [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, ← Array.getElem?_toList, this]; rfl
    have ih := declareDefs_takes hu hp ds (k + 1)
    unfold declareDefs
    rw [List.map_cons, List.sum_cons]
    have h1 : 1 ≤ d.typeWeight := by cases d <;> simp only [Def.typeWeight] <;> omega
    split
    · exact (StepsLe.tick (ih st hd' h)).mono (by omega) fun _ h' => ⟨h'.1, by omega, h'.2.2⟩
    split
    · next td =>
      refine (StepsLe.tick ((declareType_takes (by rw [hu, hk]) (hp td (by rw [← Array.mem_toList_iff]; exact List.mem_of_mem_drop (hd ▸ List.mem_cons_self))) h).bind (m := (ds.map Def.typeWeight).sum) fun st1 h1 => (ih st1 hd' h1.1).imp fun _ h' => ⟨h'.1, by have := h'.2.1; have := h1.2.1; simp only [Def.typeWeight]; omega, Nat.le_trans h1.2.2 h'.2.2⟩)).le ?_
      simp only [Def.typeWeight, TypeDef.weight]; omega
    · exact (StepsLe.tick (ih st hd' h)).mono (by omega) fun _ h' => ⟨h'.1, by omega, h'.2.2⟩

theorem own_known {n m : Nat} {own : Array (Std.HashMap String Named)} (h : ∀ u : Nat, InScope n own[u]!) (hm : n ≤ m) {names : Std.HashMap String Named} (hn : InScope m names) :
    ∀ u : Nat, InScope m (own.push names)[u]! := fun u => by
  by_cases hu : u < own.size
  · have : (own.push names)[u]! = own[u]! := by simp [Array.getElem_push, hu, Nat.lt_succ_of_lt hu]
    rw [this]; exact (h u).mono hm
  · by_cases hu' : u = own.size
    · subst hu'; simpa using hn
    · have : (own.push names)[u]! = {} := by rw [getElem!_neg]; rfl; simp; omega
      rw [this]; exact .empty _

theorem weightIn_empty (units : Array SUnit) : weightIn units #[] = 0 := by simp [weightIn]

theorem declareUnits_takes {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) : ∀ (us : List SUnit) (u : Nat) (defs : Array TDef) (pb : Nat) (own : Array (Std.HashMap String Named)),
    units.toList.drop u = us → (∀ d ∈ defs, Sourced units d) → (∀ u : Nat, InScope defs.size own[u]!) → Based units defs pb →
    StepsLe (declareUnits us u defs pb own : M σ _) (typeWeight us) fun r =>
      (∀ d ∈ r.1, Sourced units d) ∧ (∀ u : Nat, InScope r.1.size r.2[u]!) ∧ weightIn units r.1 ≤ weightIn units defs + typeWeight us ∧ ∃ n, Based units r.1 n
  | [], _, _, _, _, _, h1, h2, h3 => .pure ⟨h1, h2, by simp [typeWeight], _, h3⟩
  | unit :: us, u, defs, pb, own, hd, h1, h2, h3 => by
    have hd' : units.toList.drop (u + 1) = us := by rw [← List.drop_drop, hd]; rfl
    have hk : units[u]! = unit := by
      have : units.toList[u]? = some unit := by rw [← List.head?_drop, hd]; rfl
      rw [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, ← Array.getElem?_toList, this]; rfl
    unfold declareUnits
    refine (StepsLe.tick ((declareDefs_takes hk (hp unit (by rw [← Array.mem_toList_iff]; exact List.mem_of_mem_drop (hd ▸ List.mem_cons_self))) unit.file.defs.toList 0 _ rfl ⟨.empty _, h1, h3⟩).bind (m := typeWeight us) fun st hs => ?_)).le ?_
    · obtain ⟨a1, a2, a3⟩ := hs
      refine (declareUnits_takes hp us (u + 1) st.defs st.paramBase (own.push st.names) hd' a1.defs (own_known h2 a3 a1.names) a1.based).imp fun _ h => ⟨h.1, h.2.1, ?_, h.2.2.2⟩
      have := h.2.2.1
      dsimp only at a2
      simp only [typeWeight, List.map_cons, List.sum_cons, File.typeWeight] at *
      omega
    · simp only [typeWeight, List.map_cons, List.sum_cons, File.typeWeight]; omega

theorem stdNamed_known {t : Target} {x : String} {n e : Nat} (h : stdNamed t x = some (Named.defn e)) : e < n := by
  unfold stdNamed at h
  split at h
  · simp at h
  · split at h <;> cases h
  · cases h

theorem importNames_takes {n u : Nat} {own : Array (Std.HashMap String Named)} {module : String} {t : Target} (ho : ∀ u : Nat, InScope n own[u]!) :
    ∀ (ns : List (String × Nat)) (scope : Std.HashMap String Named) (seen : Std.HashSet String), InScope n scope →
    StepsLe (importNames u own module t ns scope seen : M σ _) ns.length fun r => InScope n r.1
  | [], _, _, h => .pure h
  | (x, off) :: ns, scope, seen, h => by
    unfold importNames
    refine (StepsLe.tick (m := ns.length) ?_).le (by simp; omega)
    split
    · exact .throw nofun
    split
    · exact .throw nofun
    split
    · next y hy =>
      refine importNames_takes ho ns _ _ (h.insert ?_)
      rintro e rfl
      split at hy
      · next k => exact ho k x e (by simpa using hy)
      · exact stdNamed_known hy
    · exact .throw nofun

theorem scopeOf_takes {n u : Nat} {own : Array (Std.HashMap String Named)} (ho : ∀ u : Nat, InScope n own[u]!) :
    ∀ (is : List (Import × Target)) (scope : Std.HashMap String Named) (seen : Std.HashSet String), InScope n scope →
    StepsLe (scopeOf u own is scope seen : M σ _) (is.map fun i => i.1.weight).sum (InScope n)
  | [], _, _, h => .pure h
  | (i, t) :: is, scope, seen, h => by
    unfold scopeOf
    refine (StepsLe.tick ((importNames_takes ho _ _ _ h).bind (m := (is.map fun i => i.1.weight).sum) fun r hr => ?_)).le ?_
    · exact scopeOf_takes ho is _ _ hr
    · simp [Import.weight]; omega

theorem zip_weight (is : List Import) (ts : List Target) : ((is.zip ts).map fun i => i.1.weight).sum ≤ (is.map Import.weight).sum := by
  induction is generalizing ts with
  | nil => simp
  | cons i is ih => cases ts with
    | nil => simp
    | cons t ts => have := ih ts; simp; omega

theorem scopesOf_takes {n : Nat} {own : Array (Std.HashMap String Named)} (ho : ∀ u : Nat, InScope n own[u]!) :
    ∀ (us : List SUnit) (u : Nat) (out : Array (Std.HashMap String Named)), (∀ u : Nat, InScope n out[u]!) →
    StepsLe (scopesOf own us u out : M σ _) (typeWeight us) fun r => ∀ u : Nat, InScope n r[u]!
  | [], _, _, h => .pure h
  | unit :: us, u, out, h => by
    unfold scopesOf
    refine (StepsLe.tick ((scopeOf_takes ho _ _ _ (ho u)).bind (m := typeWeight us) fun r hr => ?_)).le ?_
    · exact scopesOf_takes ho us _ _ (own_known h (Nat.le_refl _) hr)
    · have := zip_weight unit.file.imports.toList unit.imports.toList
      simp only [typeWeight, List.map_cons, List.sum_cons, File.typeWeight, Array.toList_zip] at *
      omega

/-- What the types of all files take to go through. -/
def allWeight (units : Array SUnit) : Nat := typeWeight units.toList

theorem declare_takes {units : Array SUnit} (hp : ∀ u ∈ units, u.file.Parsed) : StepsLe (declare units : M σ _) (2 * allWeight units) fun r =>
    (∀ d ∈ r.1, Sourced units d) ∧ (∀ u : Nat, InScope r.1.size r.2[u]!) ∧ weightIn units r.1 ≤ allWeight units ∧ ∀ d ∈ r.1, d.paramBase + d.arity ≤ allWeight units := by
  unfold declare
  have he : ∀ n u : Nat, InScope n (#[] : Array (Std.HashMap String Named))[u]! := fun n u => by
    rw [getElem!_neg _ _ (by simp)]; exact .empty _
  refine ((declareUnits_takes (σ := σ) hp units.toList 0 #[] 0 #[] rfl (by simp) (he _) ⟨by simp, Nat.zero_le _⟩).bind (m := allWeight units) fun r hr => ?_).le (by unfold allWeight; omega)
  obtain ⟨h1, h2, h3, n, h4⟩ := hr
  have hw : weightIn units r.1 ≤ allWeight units := by rw [weightIn_empty] at h3; unfold allWeight; omega
  exact ((scopesOf_takes h2 units.toList 0 #[] (he _)).bind (m := 0) fun s hs => .pure ⟨h1, hs, hw, fun d hd => by have := h4.1 d hd; have := h4.2; dsimp only at *; omega⟩).le (Nat.le_refl _)

/-! ## Nodes -/

theorem preludeScope_known : InScope 0 preludeScope := by
  have : ∀ (l : List (String × Named)) (m : Std.HashMap String Named), InScope 0 m → (∀ x ∈ l, ∀ e, x.2 ≠ .defn e) → InScope 0 (m.insertMany l) := by
    intro l
    induction l with
    | nil => intro m h _; simpa using h
    | cons x l ih =>
      intro m h hl
      rw [Std.HashMap.insertMany_cons]
      exact ih _ (h.insert fun e he => absurd he (hl x List.mem_cons_self e)) fun y hy => hl y (List.mem_cons_of_mem _ hy)
  unfold preludeScope
  rw [Std.HashMap.ofList_eq_insertMany_empty]
  refine this _ _ (.empty _) ?_
  simp [prelude]

structure Ctx.Ok (C : Ctx) : Prop where
  names : ∀ n e, C.named n = some (Named.defn e) → e < C.defs.size
  params : ∀ (p : String) (i : Nat), C.params[p]? = some i → i < C.d.arity

/-- What a node names is there: a parameter of its definition (which has `arity`), definitions with as many parameters as are given, or none for a spread. -/
structure NamesThere (defs : Array TDef) (arity : Nat) (node : Node) : Prop where
  param : ∀ i, node = .param i → i < arity
  named : ∀ e args, node = .named e args → e < defs.size ∧ args.size = defs[e]!.arity
  spread : ∀ e off, Member.spread e off ∈ node.members → e < defs.size ∧ defs[e]!.arity = 0

/-- A node made of a written type expression. -/
structure FromT (C : Ctx) (t : TNode) (node : Node) : Prop where
  parts : node.parts = t.kids.map (C.base + ·)
  ok : NamesThere C.defs C.d.arity node
  width : 1 + node.width ≤ 3 * t.weight

theorem arity_takes (C : Ctx) (n : String) (off : Nat) (args : Array Nat) (k : Nat) : StepsLe (C.arity n off args k : M σ Unit) 0 fun _ => args.size = k := by
  unfold Ctx.arity
  split
  · exact .throw nofun
  · next h => exact .pure (by simpa using h)

theorem size_one {args : Array Nat} (h : args.size = 1) : args.toList = [args[0]!] := by
  obtain ⟨l⟩ := args
  match l, h with
  | [a], _ => rfl

theorem size_two {args : Array Nat} (h : args.size = 2) : args.toList = [args[0]!, args[1]!] := by
  obtain ⟨l⟩ := args
  match l, h with
  | [a, b], _ => rfl

theorem NamesThere.plain {defs : Array TDef} {arity : Nat} {node : Node} (h1 : ∀ i, node ≠ .param i) (h2 : ∀ e args, node ≠ .named e args) (h3 : node.members = []) :
    NamesThere defs arity node :=
  ⟨fun i h => absurd h (h1 i), fun e args h => absurd h (h2 e args), fun e off h => by rw [h3] at h; cases h⟩

theorem app_takes {C : Ctx} (hC : C.Ok) (last : Bool) (n : String) (off : Nat) (args : Array Nat) :
    StepsLe (C.app last n off args : M σ _) 0 fun r => r.1.parts = args.toList ∧ NamesThere C.defs C.d.arity r.1 ∧ r.1.width ≤ 2 + args.size ∧ ∀ x, r.2 = some x → x ∈ args.toList := by
  unfold Ctx.app
  split
  · exact .throw nofun
  · refine ((arity_takes C n off args 0).bind (m := 0) fun _ h => .pure ⟨?_, .plain (by simp) (by simp) rfl, by simp [Node.width], by simp⟩)
    rw [Array.size_eq_zero_iff.mp h]; rfl
  · refine ((arity_takes C n off args 1).bind (m := 0) fun _ h => .pure ⟨(size_one h).symm, .plain (by simp) (by simp) rfl, by simp [Node.width], by simp⟩)
  · refine ((arity_takes C n off args 2).bind (m := 0) fun _ h => .pure ⟨(size_two h).symm, .plain (by simp) (by simp) rfl, by simp [Node.width], by simp⟩)
  · refine ((arity_takes C n off args 1).bind (m := 0) fun _ h => ?_)
    split
    · exact .throw nofun
    · exact .pure ⟨(size_one h).symm, .plain (by simp) (by simp) rfl, by simp [Node.width], by simp [size_one h]⟩
  · next e he =>
    refine ((arity_takes C n off args _).bind (m := 0) fun _ h => ?_)
    have : (Node.named e args).parts = args.toList ∧ NamesThere C.defs C.d.arity (.named e args) ∧ (Node.named e args).width ≤ 2 + args.size ∧ ∀ x, (none : Option Nat) = some x → x ∈ args.toList :=
      ⟨rfl, ⟨by simp, fun e' args' h' => by cases h'; exact ⟨hC.names _ _ he, h⟩, fun _ _ h => by cases h⟩, by simp [Node.width], by simp⟩
    split
    · exact .throw nofun
    · split
      · exact .warn (.pure this)
      · exact .pure this

theorem spread_takes {C : Ctx} (hC : C.Ok) (n : String) (off : Nat) :
    StepsLe (C.spread n off : M σ _) 0 fun m => ∃ e, m = .spread e off ∧ e < C.defs.size ∧ C.defs[e]!.arity = 0 := by
  unfold Ctx.spread
  split
  · exact .throw nofun
  · next e he =>
    split
    · exact .throw nofun
    next ha =>
    split
    · exact .throw nofun
    · have : ∃ e', Member.spread e off = .spread e' off ∧ e' < C.defs.size ∧ C.defs[e']!.arity = 0 := ⟨e, rfl, hC.names _ _ he, by simpa using ha⟩
      split
      · exact .warn (.pure this)
      · exact .pure this
  · exact .throw nofun

/-- The members `new` are after those of `out`: their parts are `kids`, what they spread is there, and they are `w` wide. -/
structure NewMembers (C : Ctx) (kids : List Nat) (w : Nat) (out out' : Array Member) (new : List Member) : Prop where
  out : out'.toList = out.toList ++ new
  parts : new.flatMap Member.parts = kids.map (C.base + ·)
  spread : ∀ e off, Member.spread e off ∈ new → e < C.defs.size ∧ C.defs[e]!.arity = 0
  width : (new.map Member.width).sum ≤ w

theorem NewMembers.cons {C : Ctx} {kids ks : List Nat} {w w' : Nat} {out out' : Array Member} {new : List Member} {m : Member} (h : NewMembers C kids w (out.push m) out' new)
    (hp : m.parts = ks.map (C.base + ·)) (hs : ∀ e off, m = .spread e off → e < C.defs.size ∧ C.defs[e]!.arity = 0) (hw : m.width ≤ w') :
    NewMembers C (ks ++ kids) (w' + w) out out' (m :: new) := by
  refine ⟨by simp [h.out], by rw [List.flatMap_cons, h.parts, hp, List.map_append], fun e off he => ?_, by have := h.width; simp; omega⟩
  rcases List.mem_cons.mp he with he | he
  · exact hs e off he.symm
  · exact h.spread e off he

theorem fields_takes {C : Ctx} (hC : C.Ok) : ∀ (ms : List Mem) (out : Array Member) (syms : Syms), StepsLe (C.fields ms out syms : M σ _) ms.length fun r =>
    ∃ new, NewMembers C (ms.flatMap Mem.kids) (ms.map fun m => 1 + m.kids.length).sum out r.1 new
  | [], _, _ => .pure ⟨[], by simp, rfl, by simp, by simp⟩
  | .field key optional ty dep :: ms, out, syms => by
    unfold Ctx.fields
    refine (StepsLe.tick ((fields_takes hC ms _ _).imp fun r h => ?_)).le (by simp; omega)
    obtain ⟨new, h⟩ := h
    exact ⟨_, h.cons (ks := [ty]) (w' := 2) rfl (by simp) (by simp [Member.width])⟩
  | .spread n off :: ms, out, syms => by
    unfold Ctx.fields
    refine (StepsLe.tick ((spread_takes hC n off).bind (m := ms.length) fun m hm => ?_)).le (by simp; omega)
    obtain ⟨e, rfl, he⟩ := hm
    refine (fields_takes hC ms _ _).imp fun r h => ?_
    obtain ⟨new, h⟩ := h
    exact ⟨_, h.cons (ks := []) (w' := 1) rfl (fun e' off' h => by cases h; exact he) (by simp [Member.width])⟩

theorem cases_takes {C : Ctx} (hC : C.Ok) : ∀ (as : List Alt) (out : Array Member) (syms : Syms), StepsLe (C.cases as out syms : M σ _) (as.map fun a => 1 + a.kids.length).sum fun r =>
    ∃ new, NewMembers C (as.flatMap Alt.kids) (as.map fun a => 1 + a.kids.length).sum out r.1 new
  | [], _, _ => .pure ⟨[], by simp, rfl, by simp, by simp⟩
  | .case tag args dep :: as, out, syms => by
    unfold Ctx.cases
    refine (StepsLe.tick ((cases_takes hC as _ _).imp fun r h => ?_)).le (by simp [Alt.kids])
    obtain ⟨new, h⟩ := h
    exact ⟨_, h.cons (ks := args.toList) (w' := 1 + args.toList.length) (by simp [Member.parts]) (by simp) (by simp [Member.width])⟩
  | .spread n off :: as, out, syms => by
    unfold Ctx.cases
    refine (StepsLe.tick ((spread_takes hC n off).bind (m := (as.map fun a => 1 + a.kids.length).sum) fun m hm => ?_)).le (by simp [Alt.kids])
    obtain ⟨e, rfl, he⟩ := hm
    refine (cases_takes hC as _ _).imp fun r h => ?_
    obtain ⟨new, h⟩ := h
    exact ⟨_, h.cons (ks := []) (w' := 1) rfl (fun e' off' h => by cases h; exact he) (by simp [Member.width])⟩

theorem NewMembers.ok {C : Ctx} {kids : List Nat} {w : Nat} {out : Array Member} {new : List Member} (h : NewMembers C kids w #[] out new) (closed : Bool) :
    (Node.record closed out).parts = kids.map (C.base + ·) ∧ (Node.variant closed out).parts = kids.map (C.base + ·) ∧
    NamesThere C.defs C.d.arity (.record closed out) ∧ NamesThere C.defs C.d.arity (.variant closed out) ∧
    (Node.record closed out).width ≤ w ∧ (Node.variant closed out).width ≤ w := by
  have e : out.toList = new := by simpa using h.out
  refine ⟨by simp only [Node.parts, e]; exact h.parts, by simp only [Node.parts, e]; exact h.parts, ⟨by simp, by simp, ?_⟩, ⟨by simp, by simp, ?_⟩, ?_, ?_⟩
  · simp only [Node.members, e]; exact h.spread
  · simp only [Node.members, e]; exact h.spread
  · simp only [Node.width, e]; exact h.width
  · simp only [Node.width, e]; exact h.width

theorem node_takes {C : Ctx} (hC : C.Ok) (last : Bool) (t : TNode) (syms : Syms) :
    StepsLe (C.node last t syms : M σ _) t.weight fun r => FromT C t r.1 ∧ ∀ x, r.2.1 = some x → x ∈ t.kids.map (C.base + ·) := by
  unfold Ctx.node
  split
  · split
    · next i hi =>
      refine .pure ⟨⟨rfl, ⟨fun j h => ?_, by simp, by simp [Node.members]⟩, by simp [Node.width, TNode.weight]⟩, by simp⟩
      cases h; exact hC.params _ _ (by simpa using hi)
    · exact .throw nofun
  · next n off args =>
    refine (StepsLe.tick ((app_takes hC last n off _).bind (m := 0) fun r h => .pure ⟨⟨?_, h.2.1, ?_⟩, ?_⟩)).le (by simp [TNode.weight])
    · simpa [TNode.kids] using h.1
    · have := h.2.2.1; simp only [Array.size_map] at this; simp only [TNode.weight]; omega
    · simpa [TNode.kids] using h.2.2.2
  · next closed ms =>
    refine ((fields_takes hC ms.toList #[] syms).bind (m := 0) fun r h => ?_).le ?_
    · obtain ⟨new, h⟩ := h
      have := h.ok closed
      exact .pure ⟨⟨this.1, this.2.2.1, by have := this.2.2.2.2.1; simp only [TNode.weight]; omega⟩, by simp⟩
    · have : ∀ l : List Mem, l.length ≤ (l.map fun m => 1 + m.kids.length).sum := by intro l; induction l <;> simp <;> omega
      have := this ms.toList; simp only [TNode.weight]; omega
  · next closed as off =>
    split
    · next h =>
      have has : as = #[] := by simp at h; exact h.2
      subst has
      split
      · intro s
        refine Exec.bind (show Exec _ _ _ _ from ?_)
        exact ⟨⟨⟨rfl, .plain (by simp) (by simp) rfl, by simp [Node.width, TNode.weight]⟩, by simp⟩, ⟨Nat.le_add_right _ _, rfl, rfl, rfl⟩⟩
      · exact .throw nofun
    · refine ((cases_takes hC as.toList #[] syms).bind (m := 0) fun r h => ?_).le (by simp only [TNode.weight]; omega)
      obtain ⟨new, h⟩ := h
      have := h.ok closed
      exact .pure ⟨⟨this.2.1, this.2.2.2.1, by have := this.2.2.2.2.2; simp only [TNode.weight]; omega⟩, by simp⟩

/-! ## The nodes of a definition, and of all -/

/-- `P` for each two at the same place, and as many of one as of the other. -/
def Each {α β : Type} (P : α → β → Prop) : List α → List β → Prop
  | [], [] => True
  | a :: as, b :: bs => P a b ∧ Each P as bs
  | _, _ => False

theorem Each.length {α β : Type} {P : α → β → Prop} : ∀ {as : List α} {bs : List β}, Each P as bs → bs.length = as.length
  | [], [], _ => rfl
  | _ :: _, _ :: _, h => by simp [h.2.length]
  | [], _ :: _, h => h.elim
  | _ :: _, [], h => h.elim

theorem Each.get {α β : Type} {P : α → β → Prop} : ∀ {as : List α} {bs : List β}, Each P as bs → ∀ (i : Nat) b, bs[i]? = some b → ∃ a, as[i]? = some a ∧ P a b
  | [], [], _, _, _, h => by simp at h
  | a :: _, _ :: _, h, 0, _, hb => ⟨a, rfl, by simp at hb; exact hb ▸ h.1⟩
  | _ :: _, _ :: _, h, i + 1, b, hb => by simpa using h.2.get i b (by simpa using hb)
  | [], _ :: _, h, _, _, _ => h.elim
  | _ :: _, [], h, _, _, _ => h.elim

/-- What the nodes of a definition add to those before. -/
structure NewNodes (C : Ctx) (k : Nat) (ts : List TNode) (st st' : NodesSt) (new : List Node) : Prop where
  nodes : st'.nodes.toList = st.nodes.toList ++ new
  owner : st'.owner.toList = st.owner.toList ++ new.map fun _ => k
  each : Each (FromT C) ts new
  item : ∀ x, st'.item = some x → st.item = some x ∨ ∃ t ∈ ts, x ∈ t.kids.map (C.base + ·)

theorem nodes_takes {C : Ctx} (hC : C.Ok) (k : Nat) : ∀ (ts : List TNode) (j : Nat) (st : NodesSt), StepsLe (C.nodes k ts j st : M σ _) (2 * (ts.map TNode.weight).sum) fun st' =>
    ∃ new, NewNodes C k ts st st' new
  | [], _, _ => .pure ⟨[], by simp, by simp, trivial, fun x h => .inl h⟩
  | t :: ts, j, st => by
    have ht : 1 ≤ t.weight := by cases t <;> simp only [TNode.weight] <;> omega
    unfold Ctx.nodes
    refine (StepsLe.tick ((node_takes hC _ t _).bind (m := 2 * (ts.map TNode.weight).sum) fun r h => ?_)).le (by simp; omega)
    refine (nodes_takes hC k ts _ _).imp fun st' h' => ?_
    obtain ⟨new, h'⟩ := h'
    refine ⟨r.1 :: new, by simp [h'.nodes], by simp [h'.owner], ⟨h.1, h'.each⟩, fun x hx => ?_⟩
    rcases h'.item x hx with hx | ⟨t', ht', hx⟩
    · dsimp only at hx
      cases hr : r.2.1 with
      | none => rw [hr] at hx; exact .inl hx
      | some y =>
        rw [hr] at hx
        have : y = x := by simpa using hx
        subst this
        exact .inr ⟨t, List.mem_cons_self, h.2 y hr⟩
    · exact .inr ⟨t', List.mem_cons_of_mem _ ht', hx⟩

theorem numbered_takes : ∀ (ps : List String) (i : Nat) (out : Std.HashMap String Nat), (∀ (p : String) (j : Nat), out[p]? = some j → j < i) →
    StepsLe (numbered ps i out : M σ _) ps.length fun out => ∀ (p : String) (j : Nat), out[p]? = some j → j < i + ps.length
  | [], _, _, h => .pure h
  | p :: ps, i, out, h => by
    unfold numbered
    refine (StepsLe.tick ((numbered_takes ps (i + 1) _ fun q j hj => ?_).imp fun out h q j hj => by have := h q j hj; simp; omega)).le (by simp; omega)
    rw [Std.HashMap.getElem?_insert] at hj
    split at hj
    · cases hj; omega
    · have := h q j hj; omega

/-- The expression `lo … v` of nodes with these parts, at most `h` deep: `TypeTree`, in the nodes of all definitions. -/
def Nest (parts : Nat → List Nat) : Nat → Nat → Nat → Prop
  | 0, _, _ => False
  | h + 1, lo, v => Tiles (Nest parts h) (parts v) lo v

theorem Tiles.shift {P P' : Nat → Nat → Prop} {b hi' : Nat} : ∀ {as : List Nat} {lo hi : Nat}, (∀ lo a, a < hi' → P lo a → P' (b + lo) (b + a)) → hi ≤ hi' →
    (∀ lo a, P lo a → lo ≤ a) → Tiles P as lo hi → Tiles P' (as.map (b + ·)) (b + lo) (b + hi)
  | [], _, _, _, _, _, h => by cases h; exact rfl
  | a :: as, lo, hi, h, hh, hle, ⟨h1, h2⟩ => by
    have : ∀ (as : List Nat) (lo hi : Nat), Tiles P as lo hi → lo ≤ hi := by
      intro as
      induction as with
      | nil => intro _ _ h; exact Nat.le_of_eq h
      | cons a as ih => intro lo hi h; have := hle _ _ h.1; have := ih _ _ h.2; omega
    have hl := this _ _ _ h2
    exact ⟨h _ _ (by omega) h1, by have := h2.shift h hh hle; rwa [Nat.add_assoc]⟩

theorem Tiles.le {P : Nat → Nat → Prop} (hle : ∀ lo a, P lo a → lo ≤ a) : ∀ {as : List Nat} {lo hi : Nat}, Tiles P as lo hi → lo ≤ hi
  | [], _, _, h => Nat.le_of_eq h
  | _ :: _, _, _, h => by have := hle _ _ h.1; have := h.2.le hle; omega

theorem TypeTree.le {ts : Array TNode} : ∀ {h lo v : Nat}, TypeTree ts h lo v → lo ≤ v
  | _ + 1, _, _, ⟨_, _, ht⟩ => ht.le fun _ _ h => h.le

theorem Nest.le {parts : Nat → List Nat} : ∀ {h lo v : Nat}, Nest parts h lo v → lo ≤ v
  | _ + 1, _, _, ht => Tiles.le (fun _ _ h => Nest.le h) ht

theorem TypeTree.nest {ts : Array TNode} {parts : Nat → List Nat} {b : Nat} (hp : ∀ (i : Nat) n, ts[i]? = some n → parts (b + i) = n.kids.map (b + ·)) :
    ∀ {h lo v : Nat}, TypeTree ts h lo v → Nest parts h (b + lo) (b + v)
  | _ + 1, lo, v, ⟨n, hn, ht⟩ => by
    unfold Nest
    rw [hp v n hn]
    exact ht.shift (hi' := v) (fun _ _ _ h => h.nest hp) (Nat.le_refl _) fun _ _ h => h.le

/-- Where a part stands: in the expression, before the node it is a part of. -/
theorem Nest.part {parts : Nat → List Nat} : ∀ {h lo v : Nat}, Nest parts h lo v → ∀ u, lo ≤ u → u ≤ v → ∀ a ∈ parts u, lo ≤ a ∧ a < u
  | h + 1, lo, v, ht, u, hu, hv, a, ha => by
    unfold Nest at ht
    have key : ∀ (as : List Nat) (lo hi : Nat), Tiles (Nest parts h) as lo hi → (∀ a ∈ as, lo ≤ a ∧ a < hi) ∧ ∀ u, lo ≤ u → u < hi → ∀ a ∈ parts u, lo ≤ a ∧ a < u := by
      intro as
      induction as with
      | nil => intro lo hi h; cases h; exact ⟨by simp, fun u h1 h2 => by omega⟩
      | cons b as ih =>
        intro lo hi ⟨h1, h2⟩
        obtain ⟨i1, i2⟩ := ih _ _ h2
        have hb := h1.le
        have hb' := h2.le fun _ _ h => Nest.le h
        refine ⟨fun a ha => ?_, fun u hu hv a ha => ?_⟩
        · rcases List.mem_cons.mp ha with rfl | ha
          · omega
          · have := i1 a ha; omega
        · by_cases hub : u ≤ b
          · exact h1.part u hu hub a ha
          · have := i2 u (by omega) hv a ha; omega
    obtain ⟨k1, k2⟩ := key _ _ _ ht
    by_cases huv : u = v
    · subst huv; exact k1 a ha
    · exact k2 u hu (by omega) a ha

end Haus.Compiled
