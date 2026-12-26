import Haus.Compiled.Proofs.Clause

/-!
# Conditions as they are written (rules.md §6.4)

`Exp.inl` writes out the calls of an expression as it stands in the file,
by the names in it; `callsOf` says what each function of the file is, from
the definitions before it. `resolved_inl`: that is what the resolved
expression is, so the theorems about programs are about the text.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- A node as written, its calls written out: `name` is what a name stands for, `xs` are the nodes before it. -/
def ENode.inl (call : String → List Inl → Inl) (name : String → Inl) (e : Exp) (xs : Array Inl) : ENode → Inl
  | .num d => .num d
  | .str s => .str s
  | .var x => name x
  | .dflt x d => .dflt (name x) d
  | .len as => .len xs[as.toList.headD 0]!
  | .has as => match e[as.toList.headD 0]! with | .var x => .has (name x) | _ => default
  | .call f as => call f (as.toList.map (xs[·]!))
  | .paren a => xs[a]!
  | .neg a => .neg xs[a]!
  | .not a => .not xs[a]!
  | .bin op a b => .bin op xs[a]! xs[b]!
  | .cmp op a b => .cmp op xs[a]! xs[b]!
  | .range a lo hi => .range xs[a]! xs[lo]! xs[hi]!
  | .set a ls => .set xs[a]! ls.toList
  | .and a b => .and xs[a]! xs[b]!
  | .or a b => .or xs[a]! xs[b]!
  | .ite c a b => .ite xs[c]! xs[a]! xs[b]!

/-- An expression as written, its calls written out. -/
def Exp.inl (call : String → List Inl → Inl) (name : String → Inl) (e : Exp) : Inl :=
  (e.foldl (fun xs n => xs.push (n.inl call name e xs)) #[])[e.size - 1]!

/-- What a name in a function's body stands for: the argument for that parameter. -/
def paramOf (params : List String) (args : List Inl) (x : String) : Inl := match params.idxOf? x with
  | some j => args.getD j default
  | none => .var x

/-- What a call of each function is, after these definitions: its body, each parameter replaced by its argument (rules.md §6.4). -/
def callsOf (ds : List Def) : String → List Inl → Inl :=
  ds.foldl (fun call d => match d with
    | .fn n _ params body => fun f args => if f = n then callInl args (body.inl call (paramOf params.toList args)) else call f args
    | _ => call) fun _ _ => default

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String}

theorem resolved_inl (S : Sem D call str) {sc : Scope} {e : Exp} {body : Array RNode} {slot : Nat → Inl} {name : String → Inl}
    {callN : String → List Inl → Inl} (hs : body.size = e.size) (ht : Tree body) (hr : ∀ i, i < e.size → Reads sc D e e[i]! body[i]!)
    (hn : ∀ (x : String) i, sc.slots[x]? = some i → slot i = name x) (hc : ∀ (f : String) k, sc.fns[f]? = some k → call k = callN f) :
    rootInl call str slot body = e.inl callN name := by
  have key : ∀ i, i < e.size → (bodyInl call str slot body)[i]! = (e.foldl (fun xs n => xs.push (ENode.inl callN name e xs n)) #[])[i]! := by
    intro i
    induction i using Nat.strongRecOn with
    | _ i ih =>
    intro hi
    rw [bodyInl_node ht (by omega)]
    obtain ⟨ys, h1, h2⟩ := (foldl_push (fun xs n => ENode.inl callN name e xs n) e.toList #[]).2.2 i (by simpa using hi)
    rw [Array.foldl_toList] at h1 h2
    have e1 : e.toList[i]! = e[i]! := by simp [hi]
    rw [e1] at h2
    simp only [Array.size_empty, Nat.zero_add] at h1 h2
    rw [h2]
    have kid : ∀ a ∈ body[i]!.kids, (bodyInl call str slot body)[a]! = ys[a]! := fun a ha => by
      have := (ht.kids i (by omega) a ha).1
      rw [h1 a this]; exact ih a this (by omega)
    have h := hr i hi
    generalize bodyInl call str slot body = X at *
    cases he : e[i]! <;> cases hb : body[i]! <;> rw [he, hb] at h <;> simp only [Reads] at h <;> rw [hb] at kid <;>
      simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at kid <;>
      simp only [nodeInl, ENode.inl]
    · rw [h]
    · rw [S.str _ _ _ h]
    · exact hn _ _ h
    · exact hn _ _ h
    · rw [hn _ _ h.1, h.2.1]
    · rw [kid, h]; rfl
    · obtain ⟨_, a, x, h3, h4, h5⟩ := h; rw [h3]; simp only [List.headD_cons, h4]; rw [hn _ _ h5]
    · obtain ⟨rfl, h3, _⟩ := h; rw [hc _ _ h3]; congr 1; exact List.map_congr_left fun a ha => kid a ha
    · rw [kid, h]
    · rw [kid, h]
    · rw [kid, h]
    · obtain ⟨rfl, rfl, rfl, _⟩ := h; rw [kid.1, kid.2]
    · obtain ⟨rfl, rfl, rfl⟩ := h; rw [kid.1, kid.2]
    · obtain ⟨rfl, rfl, rfl⟩ := h; rw [kid.1, kid.2.1, kid.2.2]
    · obtain ⟨rfl, rfl, _⟩ := h; rw [kid]
    · obtain ⟨rfl, rfl⟩ := h; rw [kid.1, kid.2]
    · obtain ⟨rfl, rfl⟩ := h; rw [kid.1, kid.2]
    · obtain ⟨rfl, rfl, rfl⟩ := h; rw [kid.1, kid.2.1, kid.2.2]
  have := ht.pos
  rw [rootInl, Exp.inl, hs]; exact key _ (by omega)

/-! ## The functions of a file -/

/-- What the numbers of the functions defined so far stand for, by their names. -/
structure FnsAre (D : FileSt) (call : Nat → List Inl → Inl) (callN : String → List Inl → Inl) (fns : Std.HashMap String Nat) : Prop where
  lt : ∀ (f : String) k, fns[f]? = some k → k < D.fns.size
  eq : ∀ (f : String) k, fns[f]? = some k → call k = callN f

/-- What later tables mean, the tables before mean too. -/
theorem Sem.back {D D' : FileSt} (h : FileLe D D') (S : Sem D' call str) : Sem D call str := by
  refine ⟨fun f F hF args => ?_, fun i s n hs => S.str i s n (h.strs _ _ hs)⟩
  obtain ⟨F', h1, h2, _⟩ := h.fns f F hF
  rw [S.call f F' h1, h2]

theorem BodyIs.mono {D D' : FileSt} {κ : String → Kind} {may : String → Bool} (hl : FileLe D D') (hD : FileOk D') (S : Sem D' call str) {names : List String}
    {body : Array RNode} {free : Array Bool} {x : Inl} (h : BodyIs κ may D call str names body free x) : BodyIs κ may D' call str names body free x := by
  obtain ⟨nf, slotsK, ks, C, rfl⟩ := h
  exact ⟨nf, slotsK, ks, ⟨hD, S, C.wf.mono hl hD.tabs, C.kinded.mono hl, C.slots⟩, rfl⟩

/-- The names `L` have the slots `k`, each name one of its own. -/
structure NamesOk (k : Names) (L : List String) : Prop where
  size : k.slots.size = L.length
  nodup : L.Nodup
  get : ∀ (x : String) i, k.names[x]? = some i ↔ L[i]? = some x

/-- The kinds of names, by their slots. -/
def KindsAre (κ : String → Kind) (may : String → Bool) (slots : Array Slot) (L : List String) : Prop :=
  ∀ (i : Nat) x, L[i]? = some x → κ x = slots[i]!.kind ∧ may x = (slots[i]!.capture && !slots[i]!.present)

/-- **A condition in scope, with its kinds found, is what is written.** -/
theorem cond_written {k : Names} {L : List String} {fns : Std.HashMap String Nat} {e : Exp} {unit off : Nat} {body : Array RNode} {w : Nat} {kd : Kind}
    {free : Array Bool} {t t1 t2 : LoadSt FileSt} (hD : FileOk t.data) (hf : ∀ (f : String) i, fns[f]? = some i → i < t.data.fns.size) (hk : NamesOk k L)
    (h1 : resolveExp { slots := k.names, fns } e unit off t = .ok (body, w) t1) (h2 : kindOf body k.slots unit off t1 = .ok (kd, free) t2) :
    FileOk t2.data ∧ FileLe t.data t2.data ∧ t2.data.fns.size = t.data.fns.size ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L → ∀ {callN : String → List Inl → Inl}, Sem t2.data call str → FnsAre t2.data call callN fns →
        BodyIs κ may t2.data call str L body free (e.inl callN .var) ∧ (e.inl callN .var).kind κ = kd := by
  obtain ⟨a1, a2, a3, a4, a5, a6⟩ := resolveExp_ok hD.tabs hf h1
  have hD1 := hD.same a1 a2 a3
  have hsz : t1.data.fns.size = t.data.fns.size := by
    refine Nat.le_antisymm (Nat.le_of_not_lt fun hlt => ?_) a2.size
    have := a3 t.data.fns.size
    rw [getElem?_of_lt hlt, Array.getElem?_eq_none (Nat.le_refl _)] at this
    cases this
  have hwf : BodyWF t1.data t1.data.fns.size L.length body := .of_reads a4 a5 a6
    (fun x i h => (List.getElem?_eq_some_iff.mp ((hk.get x i).mp h)).1) fun f i h => by rw [hsz]; exact hf f i h
  obtain ⟨b1, b2, b3, ks, b4, b5⟩ := kindOf_ok hD1 hwf h2
  refine ⟨b1, a2.trans b2, b3.trans hsz, fun {κ may} hκ {callN} S hc => ?_⟩
  have hslots : SlotsAre κ may k.slots (fun j => .var L[j]!) L.length := by
    intro i hi
    have hx : L[i]? = some L[i]! := by simp [hi]
    obtain ⟨g1, g2⟩ := hκ i _ hx
    exact ⟨g1, fun _ => ⟨_, rfl⟩, fun h => g2.trans h⟩
  have C : Checked κ may t2.data call str t1.data.fns.size L.length body k.slots ks free (fun j => .var L[j]!) :=
    ⟨b1, S, hwf.mono b2 b1.tabs, b4, hslots⟩
  have e1 : rootInl call str (fun j => .var L[j]!) body = e.inl callN .var :=
    resolved_inl S a4 a5 (fun i hi => (a6 i hi).mono b2 b1.tabs) (fun x i h => by
      have := (hk.get x i).mp h
      rw [show L[i]! = x by simp [List.getElem!_eq_getElem?_getD, this]]) hc.eq
  refine ⟨⟨_, _, ks, C, e1.symm⟩, ?_⟩
  rw [← e1, rootInl, C.kind (by have := a5.pos; omega)]; exact b5

theorem NamesOk.bind {k : Names} {L : List String} (h : NamesOk k L) {x : String} (hx : x ∉ L) (s : Slot) : NamesOk (k.bind x s) (L ++ [x]) := by
  refine ⟨by simp [Names.bind, h.size], List.nodup_append.mpr ⟨h.nodup, by simp, fun a ha b hb => by rw [List.mem_singleton] at hb; subst hb; exact fun he => hx (he ▸ ha)⟩, fun y i => ?_⟩
  show (k.names.insert x k.slots.size)[y]? = some i ↔ _
  rw [Std.HashMap.getElem?_insert]
  split
  · next he =>
    rw [beq_iff_eq] at he; subst he
    rw [h.size]
    constructor
    · intro hi; cases hi; simp
    · intro hi
      by_cases hlt : i < L.length
      · rw [List.getElem?_append_left hlt] at hi; exact absurd (List.mem_of_getElem? hi) hx
      · have := (List.getElem?_eq_some_iff.mp hi).1
        simp at this; congr 1; omega
  · next he =>
    rw [h.get]
    by_cases hlt : i < L.length
    · rw [List.getElem?_append_left hlt]
    · constructor
      · intro hi; exact absurd (List.getElem?_eq_some_iff.mp hi).1 hlt
      · intro hi
        have h3 := (List.getElem?_eq_some_iff.mp hi).1
        have : i = L.length := by simp at h3; omega
        subst this
        simp at hi; subst hi; simp at he

theorem KindsAre.bind {κ : String → Kind} {may : String → Bool} {k : Names} {L : List String} (hk : NamesOk k L) (h : KindsAre κ may k.slots L) {x : String} {s : Slot}
    (hx : κ x = s.kind ∧ may x = (s.capture && !s.present)) : KindsAre κ may (k.bind x s).slots (L ++ [x]) := by
  intro i y hy
  show κ y = (k.slots.push s)[i]!.kind ∧ _
  by_cases hlt : i < L.length
  · rw [List.getElem?_append_left hlt] at hy
    have : (k.bind x s).slots[i]! = k.slots[i]! := getElem!_push_lt (by rw [hk.size]; exact hlt)
    rw [this, getElem!_push_lt (by rw [hk.size]; exact hlt)]; exact h i y hy
  · have h3 := (List.getElem?_eq_some_iff.mp hy).1
    have : i = L.length := by simp at h3; omega
    subst this
    simp at hy; subst hy
    have e : (k.bind x s).slots[L.length]! = s := by rw [← hk.size]; exact getElem!_push_eq
    rw [e, ← hk.size, getElem!_push_eq]; exact hx

/-! ## Tables that have grown -/

/-- The strings of a file by their numbers. -/
def strOf (D : FileSt) (i : Nat) : String := ((D.strs[i]?).map (·.1)).getD ""

theorem strOf_le {D D' : FileSt} (h : FileLe D D') {i : Nat} (hi : ∃ x, D.strs[i]? = some x) : strOf D' i = strOf D i := by
  obtain ⟨x, hx⟩ := hi; rw [strOf, strOf, h.strs _ _ hx, hx]

/-- A body means the same for functions and strings that agree on those it names. -/
theorem rootInl_congr {call' : Nat → List Inl → Inl} {str' : Nat → String} {slot : Nat → Inl} {nf m : Nat} {body : Array RNode} (hb : BodyWF D nf m body)
    (h1 : ∀ f, f < D.fns.size → call' f = call f) (h2 : ∀ i, (∃ x, D.strs[i]? = some x) → str' i = str i) :
    rootInl call' str' slot body = rootInl call str slot body := by
  have key : ∀ i, i < body.size → (bodyInl call' str' slot body)[i]! = (bodyInl call str slot body)[i]! := by
    intro i
    induction i using Nat.strongRecOn with
    | _ i ih =>
    intro hi
    rw [bodyInl_node hb.tree hi, bodyInl_node hb.tree hi, nodeInl_congr (ys := bodyInl call' str' slot body) (xs := bodyInl call str slot body)
      fun a ha => ih a (hb.tree.kids i hi a ha).1 (by have := (hb.tree.kids i hi a ha).1; omega)]
    have hw := hb.node i hi
    cases hn : body[i]! <;> rw [hn] at hw <;> try rfl
    · obtain ⟨s, hs⟩ := hw; simp only [nodeInl, h2 _ ⟨_, hs⟩]
    · obtain ⟨_, F, hF, _⟩ := hw; simp only [nodeInl, h1 _ (Array.getElem?_eq_some_iff.mp hF).1]
  exact key _ (by have := hb.tree.pos; omega)

theorem BodyIs.move {D' : FileSt} {call' : Nat → List Inl → Inl} {str' : Nat → String} {κ : String → Kind} {may : String → Bool} (hl : FileLe D D') (hD : FileOk D')
    (S : Sem D' call' str') (h1 : ∀ f, f < D.fns.size → call' f = call f) (h2 : ∀ i, (∃ x, D.strs[i]? = some x) → str' i = str i) {names : List String}
    {body : Array RNode} {free : Array Bool} {x : Inl} (h : BodyIs κ may D call str names body free x) : BodyIs κ may D' call' str' names body free x := by
  obtain ⟨nf, slotsK, ks, C, rfl⟩ := h
  exact ⟨nf, slotsK, ks, ⟨hD, S, C.wf.mono hl hD.tabs, C.kinded.mono hl, C.slots⟩, (rootInl_congr C.wf h1 h2).symm⟩

theorem CheckIs.move {D' : FileSt} {call' : Nat → List Inl → Inl} {str' : Nat → String} (hl : FileLe D D') (hD : FileOk D')
    (S : Sem D' call' str') (h1 : ∀ f, f < D.fns.size → call' f = call f) (h2 : ∀ i, (∃ x, D.strs[i]? = some x) → str' i = str i) {ch : PCheck} {m : MCheck}
    (h : CheckIs D call str ch m) : CheckIs D' call' str' ch m := by
  cases h with
  | range => exact .range
  | conds e1 e2 e3 => exact .conds e1 e2 (e3.imp fun pc x h => ⟨h.1.move hl hD S h1 h2, h.2⟩)

/-- The functions mean what they did when strings and sets are added and kinds found. -/
theorem Sem.grow {D' : FileSt} (hD : FileOk D) (S : Sem D call (strOf D)) (hl : FileLe D D') (hs : D'.fns.size = D.fns.size) : Sem D' call (strOf D') := by
  refine ⟨fun f F' hF args => ?_, fun i s n h => by rw [strOf, h]; rfl⟩
  have hlt := (Array.getElem?_eq_some_iff.mp hF).1
  obtain ⟨F, hF0⟩ : ∃ F, D.fns[f]? = some F := ⟨_, getElem?_of_lt (by omega)⟩
  obtain ⟨F'', h1, h2, _⟩ := hl.fns f F hF0
  rw [hF] at h1; cases h1
  rw [S.call f F hF0, h2]
  congr 1
  exact (rootInl_congr (hD.wf f F hF0) (fun _ _ => rfl) fun i hi => strOf_le hl hi).symm

/-! ## Names of patterns -/

theorem scopeNode_names {env : Env} {rep opt : Array Bool} {off : Nat} {facts : Array PFacts} {caps caps' : Array Cap} {bound bound' : Std.HashSet String} {i : Nat} {n : PNode}
    {t t' : LoadSt FileSt} (hD : FileOk t.data) (hf : ∀ (f : String) k, env.fns[f]? = some k → k < t.data.fns.size)
    (h : scopeNode env rep opt off facts caps bound i n t = .ok (caps', bound') t') :
    FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ (∀ x, bound.contains x = true → bound'.contains x = true) ∧
      ((caps' = caps) ∨ ∃ c, caps' = caps.push c ∧ bound.contains c.name = false ∧ bound'.contains c.name = true) := by
  have same : ∀ {t : LoadSt FileSt} {t' : LoadSt FileSt}, FileOk t.data → (pure (caps, bound) : RM (Array Cap × Std.HashSet String)) t = .ok (caps', bound') t' →
      FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ (∀ x, bound.contains x = true → bound'.contains x = true) ∧
        ((caps' = caps) ∨ ∃ c, caps' = caps.push c ∧ bound.contains c.name = false ∧ bound'.contains c.name = true) := by
    intro t t' hD h
    obtain ⟨h1, rfl⟩ := pure_ok h
    cases h1; exact ⟨hD, .refl _, rfl, fun _ h => h, .inl rfl⟩
  have nd : ∀ {b : Bool} {r : String} {s s' : LoadSt FileSt} {a : Unit}, (if b then pure () else badRule env.unit off r : RM Unit) s = .ok a s' → b = true ∧ s' = s :=
    fun h => need_same h
  unfold scopeNode at h
  dsimp only at h
  cases n with
  | lit s =>
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    have e := tick_ok h1; rw [← e] at hD ⊢; exact same hD h2
  | range a b =>
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨_, rfl⟩ := nd h1; exact same hD h2
  | name n =>
    dsimp only at h
    cases hq : env.find? n with
    | none => rw [hq] at h; cases h
    | some x =>
      rw [hq] at h
      cases x with
      | chars _ _ _ => exact same hD h
      | pat q => obtain ⟨_, t1, h1, h2⟩ := bind_ok h; obtain ⟨_, rfl⟩ := nd h1; exact same hD h2
  | group _ | opt _ | star _ | seq _ | alt _ => exact same hD h
  | count _ lo hi => obtain ⟨_, t1, h1, h2⟩ := bind_ok h; obtain ⟨_, rfl⟩ := nd h1; exact same hD h2
  | cap x a r =>
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨_, rfl⟩ := nd h1
    obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
    obtain ⟨hx, rfl⟩ := nd h3
    have hx : bound.contains x = false := by simpa using hx
    have fin : ∀ {t t' : LoadSt FileSt} {c : Cap}, c.name = x → FileOk t.data → (pure (caps.push c, bound.insert x) : RM (Array Cap × Std.HashSet String)) t = .ok (caps', bound') t' →
        FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ (∀ x, bound.contains x = true → bound'.contains x = true) ∧
          ((caps' = caps) ∨ ∃ c, caps' = caps.push c ∧ bound.contains c.name = false ∧ bound'.contains c.name = true) := by
      intro t t' c hc hD h
      obtain ⟨h1, rfl⟩ := pure_ok h
      simp only [Prod.mk.injEq] at h1
      obtain ⟨rfl, rfl⟩ := h1
      exact ⟨hD, .refl _, rfl, fun y hy => by simp [hy], .inr ⟨c, rfl, by rw [hc]; exact hx, by rw [hc]; simp⟩⟩
    cases r with
    | none =>
      obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
      obtain ⟨_, rfl⟩ := pure_ok h5
      exact fin rfl hD h6
    | some lh =>
      obtain ⟨lo, hi⟩ := lh
      obtain ⟨_, t4, h7, h8⟩ := bind_ok h4
      obtain ⟨_, rfl⟩ := nd h7
      obtain ⟨_, t5, h9, h10⟩ := bind_ok h8
      obtain ⟨_, rfl⟩ := nd h9
      -- An end of the range: resolved, its kinds found.
      have one : ∀ {e : Exp} {E : End} {t t' : LoadSt FileSt}, FileOk t.data → (∀ (f : String) k, env.fns[f]? = some k → k < t.data.fns.size) →
          (resolveExp { slots := {}, fns := env.fns } e env.unit off >>= fun y => kindOf y.1 #[] env.unit off >>= fun z =>
            (if z.1 == .int then pure () else badRule env.unit off s!"the range of {x} isn't two integers" : RM Unit) >>= fun _ =>
              (pure { body := y.1, free := z.2, weight := y.2 } : RM End)) t = .ok E t' →
          FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size := by
        intro e E t t' hD hf h
        obtain ⟨⟨b, w⟩, t6, g1, g2⟩ := bind_ok h
        obtain ⟨⟨k, fr⟩, t7, g3, g4⟩ := bind_ok g2
        obtain ⟨_, t8, g5, g6⟩ := bind_ok g4
        obtain ⟨_, rfl⟩ := nd g5
        obtain ⟨_, rfl⟩ := pure_ok g6
        obtain ⟨a1, a2, a3, _⟩ := cond_written (call := fun _ _ => default) (str := fun _ => "") (k := {}) (L := []) hD hf ⟨rfl, .nil, by simp⟩ g1 g3
        exact ⟨a1, a2, a3⟩
      obtain ⟨E1, t6, g1, g2⟩ := bind_ok h10
      obtain ⟨E2, t7, g3, g4⟩ := bind_ok g2
      obtain ⟨a1, a2, a3⟩ := one hD hf g1
      obtain ⟨b1, b2, b3⟩ := one a1 (by rw [a3]; exact hf) g3
      obtain ⟨c1, c2, c3, c4⟩ := fin rfl b1 g4
      exact ⟨c1, (a2.trans b2).trans c2, c3.trans (b3.trans a3), c4⟩

/-- The captures of a pattern have names of their own, none bound before. -/
theorem scopePat_names {env : Env} {p : Pat} {bound taken : Std.HashSet String} {off : Nat} {facts : Array PFacts} {caps : Array Cap} {t t' : LoadSt FileSt}
    (hD : FileOk t.data) (hf : ∀ (f : String) k, env.fns[f]? = some k → k < t.data.fns.size) (h : scopePat env p bound off t = .ok (facts, caps, taken) t') :
    FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ (caps.toList.map (·.name)).Nodup ∧
      (∀ x, bound.contains x = true → taken.contains x = true) ∧ ∀ c ∈ caps, bound.contains c.name = false ∧ taken.contains c.name = true := by
  unfold scopePat at h
  obtain ⟨⟨rep, opt⟩, t1, h1, h2⟩ := bind_ok h
  have e1 : t1.data = t.data := by
    unfold scopeMarks at h1
    obtain ⟨⟨r, o⟩, t2, g1, g2⟩ := bind_ok h1
    obtain rfl : t2 = t1 := by
      dsimp only at g2
      split at g2
      · exact (pure_ok g2).2
      · cases g2
    rw [Std.Legacy.Range.forIn_eq_forIn_range'] at g1
    refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ g1
    obtain ⟨_, t3, k1, k2⟩ := bind_ok hr
    obtain ⟨_, rfl⟩ := pure_ok k2
    exact tick_ok k1
  rw [← e1] at hD hf ⊢
  clear h h1 e1
  have key : ∀ (ns : List PNode) (i : Nat) (facts0 : Array PFacts) (caps0 : Array Cap) (bound0 : Std.HashSet String) (t : LoadSt FileSt), FileOk t.data →
      (∀ (f : String) k, env.fns[f]? = some k → k < t.data.fns.size) → (caps0.toList.map (·.name)).Nodup → (∀ x, bound.contains x = true → bound0.contains x = true) →
      (∀ c ∈ caps0, bound.contains c.name = false ∧ bound0.contains c.name = true) → scopePat.go env off rep opt ns i facts0 caps0 bound0 t = .ok (facts, caps, taken) t' →
      FileOk t'.data ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ (caps.toList.map (·.name)).Nodup ∧
        (∀ x, bound.contains x = true → taken.contains x = true) ∧ ∀ c ∈ caps, bound.contains c.name = false ∧ taken.contains c.name = true := by
    intro ns
    induction ns with
    | nil =>
      intro i facts0 caps0 bound0 t hD hf hn hb hc h
      unfold scopePat.go at h
      obtain ⟨h1, rfl⟩ := pure_ok h
      cases h1; exact ⟨hD, .refl _, rfl, hn, hb, hc⟩
    | cons n ns ih =>
      intro i facts0 caps0 bound0 t hD hf hn hb hc h
      unfold scopePat.go at h
      obtain ⟨_, t2, h1, h2⟩ := bind_ok h
      obtain ⟨⟨caps1, bound1⟩, t3, h3, h4⟩ := bind_ok h2
      have e := tick_ok h1
      rw [← e] at hD hf ⊢
      obtain ⟨a1, a2, a3, a4, a5⟩ := scopeNode_names hD hf h3
      have step : (caps1.toList.map (·.name)).Nodup ∧ ∀ c ∈ caps1, bound.contains c.name = false ∧ bound1.contains c.name = true := by
        rcases a5 with rfl | ⟨c, rfl, h5, h6⟩
        · exact ⟨hn, fun c hc' => ⟨(hc c hc').1, a4 _ (hc c hc').2⟩⟩
        · refine ⟨?_, fun c' hc' => ?_⟩
          · rw [Array.toList_push, List.map_append]
            refine List.nodup_append.mpr ⟨hn, by simp, fun x hx y hy => ?_⟩
            simp only [List.map_cons, List.map_nil, List.mem_singleton] at hy
            subst hy
            obtain ⟨c', hc', rfl⟩ := List.mem_map.mp hx
            intro he
            have := (hc c' (Array.mem_toList_iff.mp hc')).2
            rw [he, h5] at this; cases this
          · rcases Array.mem_push.mp hc' with hc' | rfl
            · exact ⟨(hc c' hc').1, a4 _ (hc c' hc').2⟩
            · refine ⟨?_, h6⟩
              cases hbc : bound.contains c'.name with
              | false => rfl
              | true => rw [hb _ hbc] at h5; cases h5
      obtain ⟨b1, b2, b3, b4⟩ := ih (i + 1) _ caps1 bound1 t3 a1 (by rw [a3]; exact hf) step.1 (fun x hx => a4 x (hb x hx)) step.2 h4
      exact ⟨b1, a2.trans b2, b3.trans a3, b4⟩
  exact key p.toList 0 _ #[] bound t1 hD hf (by simp) (fun _ h => h) (by simp) h2

end

end Haus.Compiled
