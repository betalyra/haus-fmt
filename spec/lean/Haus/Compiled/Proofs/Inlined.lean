import Haus.Compiled.Proofs.Kinds

/-!
# Calls written out (rules.md §6.4)

`bodyInl` gives every node of a resolved expression as an expression with
its calls written out (`Inl`): a slot is what stands for it, a call is its
function's body with the arguments for the parameters, beside the arguments.
`kinded_inl`: the kinds that loading finds, once for each function, are the
kinds of these expressions, and every part has the kind its place asks for.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- The body `x` of a call beside its arguments. -/
def callInl (args : List Inl) (x : Inl) : Inl := args.foldr .beside x

/-- A node with its calls written out, from the nodes `xs` before it. -/
def nodeInl (call : Nat → List Inl → Inl) (str : Nat → String) (slot : Nat → Inl) (xs : Array Inl) : RNode → Inl
  | .num d => .num d
  | .str i => .str (str i)
  | .slot i | .name i => slot i
  | .has i => .has (slot i)
  | .dflt i d _ => .dflt (slot i) d
  | .len a => .len xs[a]!
  | .call f as => call f (as.toList.map (xs[·]!))
  | .paren a => xs[a]!
  | .neg a => .neg xs[a]!
  | .not a => .not xs[a]!
  | .bin op a b => .bin op xs[a]! xs[b]!
  | .cmp op a b => .cmp op xs[a]! xs[b]!
  | .set a ls _ => .set xs[a]! ls.toList
  | .range a lo hi => .range xs[a]! xs[lo]! xs[hi]!
  | .and a b => .and xs[a]! xs[b]!
  | .or a b => .or xs[a]! xs[b]!
  | .ite c a b => .ite xs[c]! xs[a]! xs[b]!

/-- The nodes of an expression, its calls written out. -/
def bodyInl (call : Nat → List Inl → Inl) (str : Nat → String) (slot : Nat → Inl) (body : Array RNode) : Array Inl :=
  body.foldl (fun xs n => xs.push (nodeInl call str slot xs n)) #[]

/-- The whole expression: its last node. -/
def rootInl (call : Nat → List Inl → Inl) (str : Nat → String) (slot : Nat → Inl) (body : Array RNode) : Inl :=
  (bodyInl call str slot body)[body.size - 1]!

/-- What the numbers of a file's functions and strings stand for. -/
structure Sem (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) : Prop where
  call : ∀ (f : Nat) F, D.fns[f]? = some F → ∀ args, call f args = callInl args (rootInl call str (args.getD · default) F.body)
  str : ∀ (i : Nat) s n, D.strs[i]? = some (s, n) → str i = s

/-! ## Reading a body by its places -/

/-- Lists built by pushing: what was there stays, the next is made from it. -/
theorem foldl_push {α β : Type} [Inhabited α] [Inhabited β] (f : Array β → α → β) : ∀ (l : List α) (xs : Array β),
    (l.foldl (fun xs n => xs.push (f xs n)) xs).size = xs.size + l.length ∧
    (∀ i, i < xs.size → (l.foldl (fun xs n => xs.push (f xs n)) xs)[i]! = xs[i]!) ∧
    ∀ i, i < l.length → ∃ ys : Array β, (∀ j, j < xs.size + i → ys[j]! = (l.foldl (fun xs n => xs.push (f xs n)) xs)[j]!) ∧
      (l.foldl (fun xs n => xs.push (f xs n)) xs)[xs.size + i]! = f ys l[i]! := by
  intro l
  induction l with
  | nil => intro xs; exact ⟨rfl, fun _ _ => rfl, fun i h => by simp at h⟩
  | cons a l ih =>
    intro xs
    obtain ⟨h1, h2, h3⟩ := ih (xs.push (f xs a))
    rw [Array.size_push] at h1 h2 h3
    simp only [List.foldl_cons]
    refine ⟨by rw [h1, List.length_cons]; omega, fun i hi => by rw [h2 i (by omega), getElem!_push_lt hi], fun i hi => ?_⟩
    cases i with
    | zero =>
      refine ⟨xs, fun j hj => by rw [h2 j (by omega), getElem!_push_lt (by omega)], ?_⟩
      rw [Nat.add_zero, h2 _ (by omega), getElem!_push_eq]; rfl
    | succ i =>
      obtain ⟨ys, h4, h5⟩ := h3 i (by simpa using hi)
      refine ⟨ys, fun j hj => h4 j (by omega), ?_⟩
      rw [show xs.size + (i + 1) = xs.size + 1 + i by omega, h5]; rfl

theorem nodeInl_congr {call : Nat → List Inl → Inl} {str : Nat → String} {slot : Nat → Inl} {xs ys : Array Inl} {n : RNode}
    (h : ∀ a ∈ n.kids, ys[a]! = xs[a]!) : nodeInl call str slot ys n = nodeInl call str slot xs n := by
  cases n <;> simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h <;>
    simp only [nodeInl, h]
  congr 1; exact List.map_congr_left h

variable {call : Nat → List Inl → Inl} {str : Nat → String} {slot : Nat → Inl}

theorem bodyInl_size (body : Array RNode) : (bodyInl call str slot body).size = body.size := by
  have := (foldl_push (nodeInl call str slot) body.toList #[]).1
  rw [Array.foldl_toList] at this
  simpa [bodyInl] using this

/-- Each node is made from its parts. -/
theorem bodyInl_node {body : Array RNode} (ht : Tree body) {i : Nat} (hi : i < body.size) :
    (bodyInl call str slot body)[i]! = nodeInl call str slot (bodyInl call str slot body) body[i]! := by
  obtain ⟨ys, h1, h2⟩ := (foldl_push (nodeInl call str slot) body.toList #[]).2.2 i (by simpa using hi)
  rw [Array.foldl_toList] at h1 h2
  have e : body.toList[i]! = body[i]! := by simp [hi]
  rw [e] at h2
  simp only [Array.size_empty, Nat.zero_add] at h1 h2
  rw [show bodyInl call str slot body = Array.foldl (fun xs n => xs.push (nodeInl call str slot xs n)) #[] body from rfl, h2]
  exact nodeInl_congr fun a ha => h1 a (ht.kids i hi a ha).1

/-! ## Kinds -/

variable {κ : String → Kind} {may : String → Bool} {ι : String → Option Iv}

theorem callInl_kind (args : List Inl) (x : Inl) : (callInl args x).kind κ = x.kind κ := by
  induction args with
  | nil => rfl
  | cons a args ih => exact ih

theorem callInl_iv (args : List Inl) (x : Inl) : (callInl args x).iv ι = x.iv ι := by
  induction args with
  | nil => rfl
  | cons a args ih => exact ih

theorem callInl_lit (args : List Inl) (x : Inl) : (callInl args x).lit? = x.lit? := by
  induction args with
  | nil => rfl
  | cons a args ih => exact ih

theorem callInl_eval {ρ : String → V} (args : List Inl) (x : Inl) : (callInl args x).eval ρ = x.eval ρ := by
  induction args with
  | nil => rfl
  | cons a args ih => exact ih

theorem callInl_WK (args : List Inl) (x : Inl) : (callInl args x).WK κ may ↔ (∀ a ∈ args, a.WK κ may) ∧ x.WK κ may := by
  induction args with
  | nil => simp [callInl]
  | cons a args ih =>
    show (a.WK κ may ∧ (callInl args x).WK κ may) ↔ _
    rw [ih]; simp [and_assoc]

theorem callInl_Fits (args : List Inl) (x : Inl) : (callInl args x).Fits κ ι ↔ (∀ a ∈ args, a.Fits κ ι) ∧ x.Fits κ ι := by
  induction args with
  | nil => simp [callInl]
  | cons a args ih =>
    show (a.Fits κ ι ∧ (callInl args x).Fits κ ι) ↔ _
    rw [ih]; simp [and_assoc]

/-- What stands for the slots is what the slots say: a capture is a name, and of the kind the slot has. -/
def SlotsAre (κ : String → Kind) (may : String → Bool) (slots : Array Slot) (slot : Nat → Inl) (m : Nat) : Prop :=
  ∀ i, i < m → (slot i).kind κ = slots[i]!.kind ∧ (slots[i]!.capture = true → ∃ x, slot i = .var x) ∧
    ((slots[i]!.capture && !slots[i]!.present) = false → (slot i).WK κ may)

theorem given_ok {b : Bool} {r : String} {k k' : Kind} {fs fs' : List Nat}
    (h : (if b then Except.ok (k', fs') else Except.error r : Except String (Kind × List Nat)) = .ok (k, fs)) :
    b = true ∧ k' = k ∧ fs' = fs := by
  cases b
  · cases h
  · cases h; exact ⟨rfl, rfl, rfl⟩

theorem litAt {body : Array RNode} {b : Nat} {t : CmpTy}
    (h : (match body[b]! with | .num d => some d | _ => (none : Option Dec)).any (litFits t) = true) :
    ∃ d, body[b]! = .num d ∧ litFits t d = true := by
  cases hb : body[b]! <;> rw [hb] at h <;> try cases h
  exact ⟨_, rfl, by simpa using h⟩

/--
**The kinds that loading finds are those of the expression with its calls
written out** (rules.md §6.1, §6.4), and every part of it has the kind its
place asks for, but the name in a `has(x)`, which may be absent.
-/
theorem kinded_inl {D : FileSt} (hD : FileOk D) (S : Sem D call str) : ∀ (nf : Nat) {ns : Nat} {body : Array RNode} {slots : Array Slot}
    {ks : Array Kind} {free : Array Bool} {slot : Nat → Inl}, BodyWF D nf ns body → KindedTo D slots body ks free body.size →
    SlotsAre κ may slots slot ns → ∀ i, i < body.size → ((bodyInl call str slot body)[i]!).kind κ = ks[i]! ∧
      (body[i]!.isName = false → ((bodyInl call str slot body)[i]!).WK κ may) := by
  intro nf
  induction nf using Nat.strongRecOn with
  | _ nf ihf =>
  intro ns body slots ks free slot hb hk hs i
  induction i using Nat.strongRecOn with
  | _ i ih =>
  intro hi
  obtain ⟨c, fs, h1, _, h3⟩ := hk.node i hi
  have hw := hb.node i hi
  have kid : ∀ a ∈ body[i]!.kids, ((bodyInl call str slot body)[a]!).kind κ = ks[a]! ∧ ((bodyInl call str slot body)[a]!).WK κ may := by
    intro a ha
    obtain ⟨h4, h5⟩ := hb.tree.kids i hi a ha
    obtain ⟨h6, h7⟩ := ih a h4 (by omega)
    exact ⟨h6, h7 h5⟩
  have num : ∀ a d, a ∈ body[i]!.kids → body[a]! = .num d → (bodyInl call str slot body)[a]! = .num d := by
    intro a d ha hd
    rw [bodyInl_node hb.tree (by have := (hb.tree.kids i hi a ha).1; omega), hd]; rfl
  rw [bodyInl_node hb.tree hi]
  generalize bodyInl call str slot body = X at *
  generalize ks[i]! = ki at h1 ⊢
  cases hn : body[i]! with
  | num d => rw [hn] at h1; cases h1; exact ⟨rfl, fun _ => trivial⟩
  | str s => rw [hn] at h1; cases h1; exact ⟨rfl, fun _ => trivial⟩
  | slot j =>
    rw [hn] at h1 hw
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, _, h7⟩ := hs j hw
    exact ⟨by rw [← h5]; exact h6, fun _ => h7 (by simpa only [Bool.not_eq_true'] using h4)⟩
  | name j =>
    rw [hn] at h1 hw
    simp only [nodeKind, Except.ok.injEq, Prod.mk.injEq] at h1
    exact ⟨by rw [← h1.1]; exact (hs j hw).1, fun h => by cases h⟩
  | has j =>
    rw [hn] at h1 hw
    obtain ⟨h4, h5, _⟩ := given_ok h1
    exact ⟨by rw [← h5]; rfl, fun _ => (hs j hw).2.1 h4⟩
  | dflt j d s =>
    rw [hn] at h1 hw
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, h7, _⟩ := hs j hw.1
    simp only [Bool.and_eq_true] at h4
    refine ⟨by rw [← h5]; exact h6, fun _ => ⟨h7 h4.1, ?_⟩⟩
    obtain ⟨_, h4⟩ := h4
    rw [h6]
    generalize slots[j]!.kind = k at h4
    cases d <;> cases k <;> simp at h4
    · exact .inl ⟨rfl, _, rfl, h4⟩
    · exact .inr ⟨rfl, _, rfl⟩
  | len a =>
    rw [hn] at h1 kid
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, by rw [h6]; simpa [or_assoc] using h4⟩⟩
  | paren a =>
    rw [hn] at h1 kid
    cases h1
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    exact ⟨h6, fun _ => h7⟩
  | neg a | not a =>
    rw [hn] at h1 kid
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, by rw [h6]; simpa using h4⟩⟩
  | and a b | or a b =>
    rw [hn] at h1 kid
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    obtain ⟨h8, h9⟩ := kid b (by simp [RNode.kids])
    simp only [Bool.and_eq_true, beq_iff_eq] at h4
    exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, h9, h6.trans h4.1, h8.trans h4.2⟩⟩
  | bin op a b =>
    rw [hn] at h1 kid hw num
    obtain ⟨h4, h5, _⟩ := given_ok h1
    have ka : a ∈ (RNode.bin op a b).kids := by simp [RNode.kids]
    have kb : b ∈ (RNode.bin op a b).kids := by simp [RNode.kids]
    obtain ⟨h6, h7⟩ := kid a ka
    obtain ⟨h8, h9⟩ := kid b kb
    simp only [Bool.and_eq_true, beq_iff_eq] at h4
    refine ⟨by rw [← h5]; rfl, fun _ => ⟨h7, h9, h6.trans h4.1, h8.trans h4.2, ?_⟩⟩
    cases op with
    | add | sub => trivial
    | mul =>
      rcases hw with ⟨d, h, h'⟩ | ⟨d, h, h'⟩
      · exact .inl ⟨d.int, by rw [num _ _ ka h]; exact Dec.int?_int h'⟩
      · exact .inr ⟨d.int, by rw [num _ _ kb h]; exact Dec.int?_int h'⟩
    | div | mod =>
      obtain ⟨d, h, h1, h2, h3⟩ := hw
      exact ⟨d.int, by rw [num _ _ kb h]; exact Dec.int?_int h1, by simp only [Dec.int, h2]; simpa using h3⟩
  | set a ls s =>
    rw [hn] at h1 kid
    obtain ⟨h4, h5, _⟩ := given_ok h1
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, by rw [h6]; simpa using h4⟩⟩
  | ite x a b =>
    rw [hn] at h1 kid
    simp only [nodeKind] at h1
    split at h1
    · cases h1
    · next hc =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      obtain ⟨g6, g7⟩ := kid x (by simp [RNode.kids])
      obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
      obtain ⟨h8, h9⟩ := kid b (by simp [RNode.kids])
      simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at h4
      refine ⟨by rw [← h5]; exact h6, fun _ => ⟨g7, h7, h9, by rw [g6]; simpa using hc, by rw [h6, h8]; exact h4.1, by rw [h6]; exact h4.2⟩⟩
  | cmp op a b =>
    rw [hn] at h1 kid num
    have ka : a ∈ (RNode.cmp op a b).kids := by simp [RNode.kids]
    have kb : b ∈ (RNode.cmp op a b).kids := by simp [RNode.kids]
    obtain ⟨h6, h7⟩ := kid a ka
    obtain ⟨h8, h9⟩ := kid b kb
    have fin : Kind.bool = ki → CmpKinds κ op X[a]! X[b]! → (nodeInl call str slot X (.cmp op a b)).kind κ = ki ∧
        ((RNode.cmp op a b).isName = false → (nodeInl call str slot X (.cmp op a b)).WK κ may) :=
      fun h h' => ⟨h, fun _ => ⟨h7, h9, h'⟩⟩
    simp only [nodeKind] at h1
    split at h1
    · next e1 e2 => cases h1; exact fin rfl (.inl ⟨h6.trans e1, h8.trans e2⟩)
    · next e1 e2 =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      exact fin h5 (.inr (.inl ⟨h6.trans e1, h8.trans e2, by simpa using h4⟩))
    · next t t' e1 e2 =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      have : t = t' := by simpa using h4
      subst this
      exact fin h5 (.inr (.inr ⟨t, .inl ⟨h6.trans e1, h8.trans e2⟩⟩))
    · next _ t e1 _ =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      obtain ⟨d, h, h'⟩ := litAt h4
      exact fin h5 (.inr (.inr ⟨t, .inr (.inl ⟨h6.trans e1, d, num _ _ kb h, h'⟩)⟩))
    · next _ t e2 _ =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      obtain ⟨d, h, h'⟩ := litAt h4
      exact fin h5 (.inr (.inr ⟨t, .inr (.inr ⟨h8.trans e2, d, num _ _ ka h, h'⟩)⟩))
    · cases h1
  | range a lo hi' =>
    rw [hn] at h1 kid num
    have kl : lo ∈ (RNode.range a lo hi').kids := by simp [RNode.kids]
    have kh : hi' ∈ (RNode.range a lo hi').kids := by simp [RNode.kids]
    obtain ⟨h6, h7⟩ := kid a (by simp [RNode.kids])
    obtain ⟨h8, h9⟩ := kid lo kl
    obtain ⟨h10, h11⟩ := kid hi' kh
    simp only [nodeKind] at h1
    split at h1
    · next e =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      simp only [Bool.and_eq_true, beq_iff_eq] at h4
      exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, h9, h11, .inl ⟨h6.trans e, h8.trans h4.1, h10.trans h4.2⟩⟩⟩
    · next t e =>
      obtain ⟨h4, h5, _⟩ := given_ok h1
      simp only [Bool.and_eq_true] at h4
      obtain ⟨d, h, h'⟩ := litAt h4.1
      obtain ⟨d2, g, g'⟩ := litAt h4.2
      exact ⟨by rw [← h5]; rfl, fun _ => ⟨h7, h9, h11, .inr ⟨t, h6.trans e, ⟨d, num _ _ kl h, h'⟩, ⟨d2, num _ _ kh g, g'⟩⟩⟩⟩
    · cases h1
  | call f as =>
    rw [hn] at h1 kid hw
    obtain ⟨hf, F, hF, hsz⟩ := hw
    obtain ⟨F', hF', hkF⟩ := h3 f as hn
    rw [hF] at hF'; cases hF'
    have h1 := given_ok h1
    obtain ⟨g1, ks', g2, g3⟩ := hD.kinded f F _ c hF hkF
    have hbF := hD.wf f F hF
    have hargs : SlotsAre κ may (kindSlots (as.map (ks[·]!))) ((as.toList.map (X[·]!)).getD · default) F.arity := by
      intro j hj
      have hj' : j < as.size := by omega
      have ha : as[j] ∈ (RNode.call f as).kids := by simp [RNode.kids]
      obtain ⟨g4, g5⟩ := kid _ ha
      have e1 : (as.toList.map (X[·]!)).getD j default = X[as[j]]! := by simp [List.getD, hj']
      have e2 : (kindSlots (as.map (ks[·]!)))[j]! = { name := "", kind := ks[as[j]]! } := by simp [kindSlots, hj']
      simp only [e1, e2]
      exact ⟨g4, fun h => (by cases h), fun _ => g5⟩
    have hr := ihf f hf hbF g2 hargs (F.body.size - 1) (by have := hbF.tree.pos; omega)
    simp only [nodeInl, S.call f F hF, callInl_kind, callInl_WK, rootInl]
    refine ⟨by rw [hr.1, g3]; exact h1.2.1, fun _ => ⟨fun a ha => ?_, hr.2 hbF.tree.last⟩⟩
    obtain ⟨b, hb', rfl⟩ := List.mem_map.mp ha
    exact (kid b (by simpa [RNode.kids] using hb')).2

/-! ## The 64-bit check, node by node -/

/-- Which literals a node frees: those it compares with a number of any size (rules.md §6.6). -/
theorem frees {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {c : Kind} {n : RNode} {k : Kind} {fs : List Nat}
    (h : nodeKind slots body ks c n = .ok (k, fs)) {j : Nat} (hj : j ∈ fs) : (∃ d, body[j]! = .num d) ∧ ∃ t,
      (∃ op a, n = .cmp op a j ∧ ks[a]! = .cmp t) ∨ (∃ op b, n = .cmp op j b ∧ ks[b]! = .cmp t) ∨
      ∃ a lo hi, n = .range a lo hi ∧ (j = lo ∨ j = hi) ∧ ks[a]! = .cmp t := by
  have nil : fs = [] → False := by rintro rfl; cases hj
  cases n with
  | num _ | str _ | name _ | paren _ => simp only [nodeKind] at h; cases h; exact (nil rfl).elim
  | slot _ | has _ | dflt _ _ _ | len _ | neg _ | not _ | bin _ _ _ | and _ _ | or _ _ | set _ _ _ | call _ _ =>
    exact (nil (given_ok h).2.2.symm).elim
  | ite x a b =>
    simp only [nodeKind] at h
    split at h
    · cases h
    · exact (nil (given_ok h).2.2.symm).elim
  | cmp op a b =>
    simp only [nodeKind] at h
    split at h
    · cases h; exact (nil rfl).elim
    · exact (nil (given_ok h).2.2.symm).elim
    · exact (nil (given_ok h).2.2.symm).elim
    · next _ t e1 _ =>
      obtain ⟨h1, _, h2⟩ := given_ok h
      rw [← h2, List.mem_singleton] at hj; subst hj
      obtain ⟨d, hd, _⟩ := litAt h1
      exact ⟨⟨d, hd⟩, t, .inl ⟨op, a, rfl, e1⟩⟩
    · next _ t e2 _ =>
      obtain ⟨h1, _, h2⟩ := given_ok h
      rw [← h2, List.mem_singleton] at hj; subst hj
      obtain ⟨d, hd, _⟩ := litAt h1
      exact ⟨⟨d, hd⟩, t, .inr (.inl ⟨op, b, rfl, e2⟩)⟩
    · cases h
  | range a lo hi =>
    simp only [nodeKind] at h
    split at h
    · exact (nil (given_ok h).2.2.symm).elim
    · next t e =>
      obtain ⟨h1, _, h2⟩ := given_ok h
      simp only [Bool.and_eq_true] at h1
      obtain ⟨d, hd, _⟩ := litAt h1.1
      obtain ⟨d2, hd2, _⟩ := litAt h1.2
      rw [← h2] at hj
      simp only [List.mem_cons, List.not_mem_nil, or_false] at hj
      refine ⟨?_, t, .inr (.inr ⟨a, lo, hi, rfl, hj, e⟩)⟩
      rcases hj with rfl | rfl
      · exact ⟨d, hd⟩
      · exact ⟨d2, hd2⟩
    · cases h

/-- What is compared with a number of any size is one too, or a literal the node frees. -/
theorem cmp_frees {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {c : Kind} {op : CmpOp} {a b : Nat} {k : Kind}
    {fs : List Nat} (h : nodeKind slots body ks c (.cmp op a b) = .ok (k, fs)) :
    (∀ t, ks[a]! = .cmp t → (∃ t', ks[b]! = .cmp t') ∨ b ∈ fs) ∧ (∀ t, ks[b]! = .cmp t → (∃ t', ks[a]! = .cmp t') ∨ a ∈ fs) := by
  simp only [nodeKind] at h
  split at h
  · next e1 e2 => refine ⟨fun t h => ?_, fun t h => ?_⟩ <;> simp only [e1, e2, reduceCtorEq] at h
  · next e1 e2 => refine ⟨fun t h => ?_, fun t h => ?_⟩ <;> simp only [e1, e2, reduceCtorEq] at h
  · next e1 e2 => exact ⟨fun _ _ => .inl ⟨_, e2⟩, fun _ _ => .inl ⟨_, e1⟩⟩
  · next e1 _ =>
    have := (given_ok h).2.2
    exact ⟨fun _ _ => .inr (by rw [← this]; simp), fun _ _ => .inl ⟨_, e1⟩⟩
  · next e2 _ =>
    have := (given_ok h).2.2
    exact ⟨fun _ _ => .inl ⟨_, e2⟩, fun _ _ => .inr (by rw [← this]; simp)⟩
  · cases h

theorem range_frees {slots : Array Slot} {body : Array RNode} {ks : Array Kind} {c : Kind} {a lo hi : Nat} {k : Kind}
    {fs : List Nat} (h : nodeKind slots body ks c (.range a lo hi) = .ok (k, fs)) (t : CmpTy) (ht : ks[a]! = .cmp t) :
    lo ∈ fs ∧ hi ∈ fs := by
  simp only [nodeKind, ht] at h
  have := (given_ok h).2.2
  rw [← this]; simp

/-- A body as it stands when its kinds are known. -/
structure Checked (κ : String → Kind) (may : String → Bool) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String)
    (nf ns : Nat) (body : Array RNode) (slots : Array Slot) (ks : Array Kind) (free : Array Bool) (slot : Nat → Inl) : Prop where
  file : FileOk D
  sem : Sem D call str
  wf : BodyWF D nf ns body
  kinded : KindedTo D slots body ks free body.size
  slots : SlotsAre κ may slots slot ns

/-- The literal at a place is compared with a number of any size. -/
def FreeAt (body : Array RNode) (free : Array Bool) (i : Nat) : Prop := (∃ d, body[i]! = .num d) ∧ free[i]! = true

variable {D : FileSt} {nf ns : Nat} {body : Array RNode} {slots : Array Slot} {ks : Array Kind} {free : Array Bool}

theorem Checked.kind (C : Checked κ may D call str nf ns body slots ks free slot) {i : Nat} (hi : i < body.size) :
    ((bodyInl call str slot body)[i]!).kind κ = ks[i]! :=
  (kinded_inl C.file C.sem nf C.wf C.kinded C.slots i hi).1

/-- A literal that is free is compared where it stands, and nowhere else. -/
theorem Checked.free_kid (C : Checked κ may D call str nf ns body slots ks free slot) {i a : Nat} (hi : i < body.size)
    (ha : a ∈ body[i]!.kids) (hf : free[a]! = true) : ∃ t, (∃ op b, body[i]! = .cmp op b a ∧ ks[b]! = .cmp t) ∨
      (∃ op b, body[i]! = .cmp op a b ∧ ks[b]! = .cmp t) ∨
      ∃ b lo hi, body[i]! = .range b lo hi ∧ (a = lo ∨ a = hi) ∧ ks[b]! = .cmp t := by
  obtain ⟨j, hj, c, k, fs, h1, h2⟩ := C.kinded.free a hf
  have : j = i := C.wf.tree.once j i a hj hi (nodeKind_free h1 a h2) ha
  subst this
  exact (frees h1 h2).2

/--
In an expression that passes the 64-bit check every node passes it, but the
literals that are free, and the names in `has(x)`.
-/
theorem Checked.down (C : Checked κ may D call str nf ns body slots ks free slot)
    (h : (rootInl call str slot body).Fits κ ι) : ∀ i, i < body.size → body[i]!.isName = false →
      ((bodyInl call str slot body)[i]!).Fits κ ι ∨ FreeAt body free i := by
  have key : ∀ k i, i + k + 1 = body.size → body[i]!.isName = false →
      ((bodyInl call str slot body)[i]!).Fits κ ι ∨ FreeAt body free i := by
    intro k
    induction k using Nat.strongRecOn with
    | _ k ih =>
    intro i hk hn
    by_cases hl : i + 1 = body.size
    · left
      rw [show i = body.size - 1 by omega]; exact h
    · rcases C.wf.tree.used i (by omega) with hu | ⟨j, hij, hj, hkid⟩
      · rw [hn] at hu; cases hu
      · have hjn : body[j]!.isName = false := by
          cases hb : body[j]! <;> first | rfl | (rw [hb] at hkid; simp [RNode.kids] at hkid)
        obtain ⟨c, fs, h1, h2, _⟩ := C.kinded.node j hj
        have hnum : ∀ a ∈ fs, FreeAt body free a := fun a ha => ⟨(frees h1 ha).1, h2 a ha⟩
        -- An operand that is a literal beside a compared-only number.
        have ex : ∀ a b, a < body.size → b < body.size → ((bodyInl call str slot body)[a]!).isNum ∧
            ((bodyInl call str slot body)[b]!).Compared κ → (∀ t, ks[b]! = .cmp t → (∃ t', ks[a]! = .cmp t') ∨ a ∈ fs) →
            FreeAt body free a := by
          rintro a b ha hb ⟨h3, t, h4⟩ h5
          rw [C.kind hb] at h4
          rcases h5 t h4 with ⟨t', h6⟩ | h6
          · rw [← C.kind ha] at h6
            generalize (bodyInl call str slot body)[a]! = x at h3 h6
            cases x <;> simp only [Inl.isNum] at h3
            simp only [Inl.kind] at h6; split at h6 <;> cases h6
          · exact hnum a h6
        rcases ih (body.size - j - 1) (by omega) j (by omega) hjn with h3 | h3
        · rw [bodyInl_node C.wf.tree hj] at h3
          have hlt : ∀ a ∈ body[j]!.kids, a < body.size := fun a ha => by have := (C.wf.tree.kids j hj a ha).1; omega
          cases hb : body[j]! with
          | num _ | str _ | slot _ | name _ | has _ | dflt _ _ _ => rw [hb] at hkid; simp [RNode.kids] at hkid
          | len a | paren a | not a =>
            rw [hb] at hkid h3
            simp only [RNode.kids, List.mem_singleton] at hkid; subst hkid
            exact .inl h3
          | neg a | set a _ _ =>
            rw [hb] at hkid h3
            simp only [RNode.kids, List.mem_singleton] at hkid; subst hkid
            exact .inl h3.1
          | bin op a b =>
            rw [hb] at hkid h3
            simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false] at hkid
            rcases hkid with rfl | rfl
            · exact .inl h3.1
            · exact .inl h3.2.1
          | and a b | or a b =>
            rw [hb] at hkid h3
            simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false] at hkid
            rcases hkid with rfl | rfl
            · exact .inl h3.1
            · exact .inl h3.2
          | ite x a b =>
            rw [hb] at hkid h3
            simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false] at hkid
            rcases hkid with rfl | rfl | rfl
            · exact .inl h3.1
            · exact .inl h3.2.1
            · exact .inl h3.2.2.1
          | cmp op a b =>
            rw [hb] at hkid h3 h1 hlt
            have ha := hlt a (by simp [RNode.kids])
            have hb' := hlt b (by simp [RNode.kids])
            obtain ⟨h5, h6⟩ := cmp_frees h1
            simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false] at hkid
            rcases hkid with rfl | rfl
            · exact h3.1.imp id fun h => ex _ _ ha hb' h h6
            · exact h3.2.imp id fun h => ex _ _ hb' ha h h5
          | range a lo hi =>
            rw [hb] at hkid h3 h1 hlt
            have ha := hlt a (by simp [RNode.kids])
            have hl' := hlt lo (by simp [RNode.kids])
            have hh := hlt hi (by simp [RNode.kids])
            simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false] at hkid
            rcases hkid with rfl | rfl | rfl
            · exact .inl h3.1
            · exact h3.2.1.imp id fun h => ex _ _ hl' ha h fun t ht => .inr (range_frees h1 t ht).1
            · exact h3.2.2.imp id fun h => ex _ _ hh ha h fun t ht => .inr (range_frees h1 t ht).2
          | call f as =>
            rw [hb] at hkid h3
            have hw := C.wf.node j hj
            rw [hb] at hw
            obtain ⟨_, F, hF, _⟩ := hw
            simp only [nodeInl, C.sem.call f F hF, callInl_Fits] at h3
            exact .inl (h3.1 _ (List.mem_map.mpr ⟨i, by simpa [RNode.kids] using hkid, rfl⟩))
        · obtain ⟨d, h4⟩ := h3.1; rw [h4] at hkid; simp [RNode.kids] at hkid
  intro i hi
  exact key (body.size - i - 1) i (by omega)

/-- What loading checks at one node of a body: a literal that isn't free, the interval of an operation, the literals of a set, the body of a call. -/
def NodeFits (κ : String → Kind) (ι : String → Option Iv) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String)
    (X : Array Inl) (body : Array RNode) (free : Array Bool) (i : Nat) : Prop :=
  match body[i]! with
  | .num d => free[i]! = true ∨ d.Fits
  | .dflt _ d _ => d.Fits ∧ IvFits (X[i]!.iv ι)
  | .neg _ | .bin _ _ _ | .ite _ _ _ => IvFits (X[i]!.iv ι)
  | .set a ls _ => SetFits (X[a]!.iv ι) ls.toList
  | .call f as => ∀ F, D.fns[f]? = some F → (∀ a ∈ as, (X[a]!).Fits κ ι) →
      (rootInl call str ((as.toList.map (X[·]!)).getD · default) F.body).Fits κ ι
  | _ => True

/-- An expression that passes the 64-bit check passes it at every node. -/
theorem Checked.nodes (C : Checked κ may D call str nf ns body slots ks free slot)
    (h : (rootInl call str slot body).Fits κ ι) (i : Nat) (hi : i < body.size) :
    NodeFits κ ι D call str (bodyInl call str slot body) body free i := by
  unfold NodeFits
  cases hb : body[i]! with
  | str _ | slot _ | name _ | has _ | len _ | paren _ | not _ | cmp _ _ _ | range _ _ _ | and _ _ | or _ _ => trivial
  | num d =>
    rcases C.down h i hi (by rw [hb]; rfl) with h1 | h1
    · rw [bodyInl_node C.wf.tree hi, hb] at h1; exact .inr h1
    · exact .inl h1.2
  | dflt j d s | neg a | bin op a b | ite x a b | set a ls s | call f as =>
    have h1 := (C.down h i hi (by rw [hb]; rfl)).resolve_right (fun h => by obtain ⟨⟨d, h⟩, _⟩ := h; rw [hb] at h; cases h)
    rw [bodyInl_node C.wf.tree hi, hb] at h1 ⊢
    first
      | exact h1
      | exact h1.2
      | exact h1.2.2
      | exact h1.2.2.2
      | (intro F hF _
         simp only [nodeInl, C.sem.call f F hF, callInl_Fits] at h1
         exact h1.2)

/-- An expression that passes the check at every node passes it, when what stands for its slots does. -/
theorem Checked.up (C : Checked κ may D call str nf ns body slots ks free slot) (hs : ∀ j, j < ns → (slot j).Fits κ ι)
    (h : ∀ i, i < body.size → NodeFits κ ι D call str (bodyInl call str slot body) body free i) :
    (rootInl call str slot body).Fits κ ι := by
  have key : ∀ i, i < body.size → body[i]!.isName = false → ((bodyInl call str slot body)[i]!).Fits κ ι ∨ FreeAt body free i := by
    intro i
    induction i using Nat.strongRecOn with
    | _ i ih =>
    intro hi hn
    have h1 := h i hi
    have hw := C.wf.node i hi
    have kid : ∀ a ∈ body[i]!.kids, a < body.size ∧ (((bodyInl call str slot body)[a]!).Fits κ ι ∨ FreeAt body free a) := by
      intro a ha
      obtain ⟨h2, h3⟩ := C.wf.tree.kids i hi a ha
      exact ⟨by omega, ih a h2 (by omega) h3⟩
    -- A part that isn't compared.
    have all : (∀ op a b, body[i]! ≠ .cmp op a b) → (∀ a lo hi, body[i]! ≠ .range a lo hi) →
        ∀ a ∈ body[i]!.kids, ((bodyInl call str slot body)[a]!).Fits κ ι := by
      intro h2 h3 a ha
      refine (kid a ha).2.resolve_right fun hf => ?_
      obtain ⟨t, ⟨op, b, h4, _⟩ | ⟨op, b, h4, _⟩ | ⟨b, lo, hi, h4, _⟩⟩ := C.free_kid hi ha hf.2
      · exact h2 _ _ _ h4
      · exact h2 _ _ _ h4
      · exact h3 _ _ _ h4
    have num : ∀ a, a < body.size → FreeAt body free a → ((bodyInl call str slot body)[a]!).isNum := by
      rintro a ha ⟨⟨d, hd⟩, _⟩
      rw [bodyInl_node C.wf.tree ha, hd]; trivial
    have cmpd : ∀ b t, b < body.size → ks[b]! = .cmp t → ((bodyInl call str slot body)[b]!).Compared κ :=
      fun b t hb ht => ⟨t, by rw [C.kind hb]; exact ht⟩
    unfold NodeFits at h1
    rw [bodyInl_node C.wf.tree hi] at h1 ⊢
    cases hb : body[i]! with
    | num d =>
      rw [hb] at h1
      exact h1.symm.imp id fun h => ⟨⟨d, hb⟩, h⟩
    | str _ | has _ => exact .inl trivial
    | slot j => rw [hb] at hw; exact .inl (hs j hw)
    | name _ => rw [hb] at hn; cases hn
    | dflt j d s => rw [hb] at h1 hw; exact .inl ⟨h1.1, h1.2⟩
    | len a | paren a | not a =>
      rw [hb] at all
      exact .inl (all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h) a (by simp [RNode.kids]))
    | neg a | set a _ _ =>
      rw [hb] at all h1
      exact .inl ⟨all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h) a (by simp [RNode.kids]), h1⟩
    | bin op a b =>
      rw [hb] at all h1
      have all := all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h)
      exact .inl ⟨all a (by simp [RNode.kids]), all b (by simp [RNode.kids]), h1⟩
    | and a b | or a b =>
      rw [hb] at all
      have all := all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h)
      exact .inl ⟨all a (by simp [RNode.kids]), all b (by simp [RNode.kids])⟩
    | ite x a b =>
      rw [hb] at all h1
      have all := all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h)
      exact .inl ⟨all x (by simp [RNode.kids]), all a (by simp [RNode.kids]), all b (by simp [RNode.kids]), h1⟩
    | cmp op a b =>
      have ha : a ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
      have hb' : b ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
      have go : ∀ x y, (x = a ∧ y = b ∨ x = b ∧ y = a) → x ∈ body[i]!.kids → y ∈ body[i]!.kids →
          ((bodyInl call str slot body)[x]!).Fits κ ι ∨
          ((bodyInl call str slot body)[x]!).isNum ∧ ((bodyInl call str slot body)[y]!).Compared κ := by
        intro x y hxy hx hy
        refine (kid x hx).2.imp id fun hf => ⟨num x (kid x hx).1 hf, ?_⟩
        obtain ⟨t, h2⟩ := C.free_kid hi hx hf.2
        rw [hb] at h2
        obtain ⟨op', z, h4, h5⟩ | ⟨op', z, h4, h5⟩ | ⟨z, lo, hi, h4, _⟩ := h2
        · simp only [RNode.cmp.injEq] at h4
          have : y = z := by omega
          subst this; exact cmpd _ t (kid _ hy).1 h5
        · simp only [RNode.cmp.injEq] at h4
          have : y = z := by omega
          subst this; exact cmpd _ t (kid _ hy).1 h5
        · cases h4
      exact .inl ⟨go a b (.inl ⟨rfl, rfl⟩) ha hb', go b a (.inr ⟨rfl, rfl⟩) hb' ha⟩
    | range a lo hi' =>
      have ha : a ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
      have hl : lo ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
      have hh : hi' ∈ body[i]!.kids := by rw [hb]; simp [RNode.kids]
      obtain ⟨c, fs, k1, _⟩ := C.kinded.node i hi
      rw [hb] at k1
      have go : ∀ x ∈ body[i]!.kids, ((bodyInl call str slot body)[x]!).Fits κ ι ∨
          ((bodyInl call str slot body)[x]!).isNum ∧ ((bodyInl call str slot body)[a]!).Compared κ := by
        intro x hx
        refine (kid x hx).2.imp id fun hf => ⟨num x (kid x hx).1 hf, ?_⟩
        obtain ⟨t, h2⟩ := C.free_kid hi hx hf.2
        rw [hb] at h2
        obtain ⟨op', z, h4, _⟩ | ⟨op', z, h4, _⟩ | ⟨z, lo', hi'', h4, _, h5⟩ := h2
        · cases h4
        · cases h4
        · cases h4; exact cmpd _ t (kid a ha).1 h5
      refine .inl ⟨(go a ha).resolve_right ?_, go lo hl, go hi' hh⟩
      rintro ⟨h2, t, h3⟩
      generalize (bodyInl call str slot body)[a]! = x at h2 h3
      cases x <;> simp only [Inl.isNum] at h2
      simp only [Inl.kind] at h3; split at h3 <;> cases h3
    | call f as =>
      rw [hb] at all h1 hw
      obtain ⟨_, F, hF, _⟩ := hw
      have all := all (fun _ _ _ h => by cases h) (fun _ _ _ h => by cases h)
      simp only [nodeInl, C.sem.call f F hF, callInl_Fits]
      refine .inl ⟨fun x hx => ?_, h1 F hF fun a ha => all a (by simpa [RNode.kids] using ha)⟩
      obtain ⟨a, ha, rfl⟩ := List.mem_map.mp hx
      exact all a (by simpa [RNode.kids] using ha)
  have hp := C.wf.tree.pos
  refine (key (body.size - 1) (by omega) C.wf.tree.last).resolve_right fun hf => ?_
  obtain ⟨j, hj, c, k, fs, h1, h2⟩ := C.kinded.free _ hf.2
  have := (C.wf.tree.kids j hj _ (nodeKind_free h1 _ h2)).1
  omega

end Haus.Compiled
