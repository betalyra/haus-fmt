import Haus.Compiled.Parse
import Haus.Sound.Values
import Haus.Sound.Lexical

/-!
# What the parser gives for a type (core §14)

The nodes of a type definition stand in the order in which they end
(`Syntax.lean`): `TypeTree ts h lo v` says that the expression that ends at `v`
is the nodes `lo … v`, its parts one after the other before its last node,
and nested at most `h` deep. `typeDef_body`: the body of every definition
that is read is one such tree, all of it, at most 258 deep, and its nodes,
members and arguments together (`TNode.weight`) are at most two for each
character read.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

/-- The types written in a member. -/
def Mem.kids : Mem → List Nat
  | .field _ _ ty _ => [ty]
  | .spread _ _ => []

def Alt.kids : Alt → List Nat
  | .case _ args _ => args.toList
  | .spread _ _ => []

/-- The types written right in a type expression, in their order. -/
def TNode.kids : TNode → List Nat
  | .param _ _ => []
  | .app _ _ args => args.toList
  | .record _ ms => ms.toList.flatMap Mem.kids
  | .variant _ as _ => as.toList.flatMap Alt.kids

/-- `P lo a` for each of the parts, which follow one another from `lo` to `hi`. -/
def Tiles (P : Nat → Nat → Prop) : List Nat → Nat → Nat → Prop
  | [], lo, hi => lo = hi
  | a :: as, lo, hi => P lo a ∧ Tiles P as (a + 1) hi

/-- The nodes `lo … v` are one expression, at most `h` deep. -/
def TypeTree (ts : Array TNode) : Nat → Nat → Nat → Prop
  | 0, _, _ => False
  | h + 1, lo, v => ∃ n, ts[v]? = some n ∧ Tiles (TypeTree ts h) n.kids lo v

/-- What a node takes to go through: itself, its members, and what stands in it. -/
def TNode.weight : TNode → Nat
  | .param _ _ => 1
  | .app _ _ args => 1 + args.size
  | .record _ ms => 1 + (ms.toList.map fun m => 1 + m.kids.length).sum
  | .variant _ as _ => 1 + (as.toList.map fun a => 1 + a.kids.length).sum

def weightOf (ts : Array TNode) : Nat := (ts.toList.map TNode.weight).sum

theorem Tiles.mono {P P' : Nat → Nat → Prop} (h : ∀ lo a, P lo a → P' lo a) : ∀ {as : List Nat} {lo hi : Nat}, Tiles P as lo hi → Tiles P' as lo hi
  | [], _, _, h' => h'
  | _ :: _, _, _, ⟨h1, h2⟩ => ⟨h _ _ h1, h2.mono h⟩

theorem Tiles.append {P : Nat → Nat → Prop} : ∀ {as bs : List Nat} {lo mid hi : Nat}, Tiles P as lo mid → Tiles P bs mid hi → Tiles P (as ++ bs) lo hi
  | [], _, _, _, _, h, h' => by cases h; exact h'
  | _ :: _, _, _, _, _, ⟨h1, h2⟩, h' => ⟨h1, h2.append h'⟩

theorem TypeTree.deeper {ts : Array TNode} : ∀ {h h' lo v : Nat}, h ≤ h' → TypeTree ts h lo v → TypeTree ts h' lo v
  | 0, _, _, _, _, h => h.elim
  | _ + 1, 0, _, _, hh, _ => absurd hh (by omega)
  | _ + 1, _ + 1, _, _, hh, ⟨n, hn, ht⟩ => ⟨n, hn, ht.mono fun _ _ h => h.deeper (by omega)⟩

theorem TypeTree.lt {ts : Array TNode} : ∀ {h lo v : Nat}, TypeTree ts h lo v → v < ts.size
  | _ + 1, _, _, ⟨_, hn, _⟩ => (Array.getElem?_eq_some_iff.mp hn).1

/-- `ts'` is `ts` with more nodes after it. -/
def Longer (ts ts' : Array TNode) : Prop := ∀ (i : Nat) n, ts[i]? = some n → ts'[i]? = some n

theorem Longer.refl (ts : Array TNode) : Longer ts ts := fun _ _ h => h
theorem Longer.trans {a b c : Array TNode} (h : Longer a b) (h' : Longer b c) : Longer a c := fun i n hn => h' i n (h i n hn)
theorem Longer.push (ts : Array TNode) (n : TNode) : Longer ts (ts.push n) := fun i m h => by
  have := (Array.getElem?_eq_some_iff.mp h).1
  rw [Array.getElem?_push, ite_eq_right (by omega)]; exact h

theorem TypeTree.longer {ts ts' : Array TNode} (hl : Longer ts ts') : ∀ {h lo v : Nat}, TypeTree ts h lo v → TypeTree ts' h lo v
  | _ + 1, _, _, ⟨n, hn, ht⟩ => ⟨n, hl _ _ hn, ht.mono fun _ _ h => h.longer hl⟩

namespace Parse

/-! ## What a part of the parser leaves -/

/-- When `x` ends with an answer, `Q` holds for it and the state. -/
def Gives {α : Type} (x : P α) (s : St) (Q : α → St → Prop) : Prop :=
  match x s with
  | .ok a t => Q a t
  | .error _ _ => True

variable {α β : Type} {s : St}

theorem Gives.pure {a : α} {Q : α → St → Prop} (h : Q a s) : Gives (Pure.pure a) s Q := h

theorem Gives.bind {x : P α} {f : α → P β} {Q : β → St → Prop} (h : Gives x s fun a t => Gives (f a) t Q) : Gives (x >>= f) s Q := by
  unfold Gives at *
  simp only [Bind.bind, EStateM.bind]
  cases hx : x s <;> rw [hx] at h <;> exact h

theorem Gives.mono {x : P α} {Q Q' : α → St → Prop} (h : Gives x s Q) (hQ : ∀ a t, Q a t → Q' a t) : Gives x s Q' := by
  unfold Gives at *
  cases hx : x s <;> rw [hx] at h
  · exact hQ _ _ h
  · trivial

theorem Gives.get {f : St → P β} {Q : β → St → Prop} (h : Gives (f s) s Q) : Gives (MonadState.get >>= f) s Q := h
theorem Gives.fail {c : Code} {r : String} {Q : α → St → Prop} : Gives (Parse.fail c r : P α) s Q := trivial
theorem Gives.failAt {c : Code} {r : String} {o : Nat} {Q : α → St → Prop} : Gives (Parse.failAt c r o : P α) s Q := trivial
theorem Gives.expected {w : String} {c : Code} {Q : α → St → Prop} : Gives (Parse.expected w c : P α) s Q := trivial

/-- `t` is `s` with `k` characters read at least; the nodes of the type are the same. -/
structure Read (k : Nat) (s t : St) : Prop where
  ts : t.ts = s.ts
  rest : t.rest.length + k ≤ s.rest.length

theorem Read.refl (s : St) : Read 0 s s := ⟨rfl, Nat.le_refl _⟩
theorem Read.trans {k m : Nat} {s t u : St} (h : Read k s t) (h' : Read m t u) : Read (k + m) s u :=
  ⟨h'.ts.trans h.ts, by have := h.rest; have := h'.rest; omega⟩
theorem Read.mono {k m : Nat} {s t : St} (h : Read k s t) (hm : m ≤ k) : Read m s t := ⟨h.ts, by have := h.rest; omega⟩

theorem adv_read (k : Nat) (s : St) : Gives (adv k) s fun _ t => Read (min k s.rest.length) s t :=
  ⟨rfl, by show (s.rest.drop k).length + _ ≤ _; rw [List.length_drop]; omega⟩

theorem wsGo_le : ∀ (w : Ws) (t : Text) (o : Nat) (r : Text) (o' : Nat), wsGo w t o = .ok (r, o') → r.length ≤ t.length := by
  intro w t o
  fun_induction wsGo w t o <;> intro r' o' h
  all_goals first
    | cases h; done
    | (cases h; exact Nat.le_refl _)
    | (rename_i ih; have := ih _ _ h; simp only [List.length_cons] at *; omega)

/-- A part that reads `k` characters at least. -/
def Reads {α : Type} (x : P α) (k : Nat) : Prop := ∀ s, Gives x s fun _ t => Read k s t

theorem Reads.pure {a : α} : Reads (Pure.pure a : P α) 0 := fun s => .refl s
theorem Reads.fail {c : Code} {r : String} {k : Nat} : Reads (Parse.fail c r : P α) k := fun _ => trivial
theorem Reads.failAt {c : Code} {r : String} {o k : Nat} : Reads (Parse.failAt c r o : P α) k := fun _ => trivial
theorem Reads.expected {w : String} {c : Code} {k : Nat} : Reads (Parse.expected w c : P α) k := fun _ => trivial
theorem Reads.bind {x : P α} {f : α → P β} {k m : Nat} (h : Reads x k) (hf : ∀ a, Reads (f a) m) : Reads (x >>= f) (k + m) := fun s =>
  Gives.bind <| (h s).mono fun a t ht => (hf a t).mono fun _ _ hu => ht.trans hu
theorem Reads.mono {x : P α} {k m : Nat} (h : Reads x k) (hm : m ≤ k) : Reads x m := fun s => (h s).mono fun _ _ ht => ht.mono hm
theorem Reads.adv {k : Nat} : Reads (adv k) 0 := fun s => (adv_read k s).mono fun _ _ h => h.mono (Nat.zero_le _)
theorem Reads.bind0 {x : P α} {f : α → P β} (h : Reads x 0) (hf : ∀ a, Reads (f a) 0) : Reads (x >>= f) 0 := h.bind hf
theorem Reads.get0 {f : St → P β} {k : Nat} (h : ∀ s, Reads (f s) k) : Reads (MonadState.get >>= f) k := fun s => h s s

theorem ws_reads : Reads ws 0 := fun s => by
  unfold ws
  refine Gives.get ?_
  split
  · split
    · split
      · next r o h => exact ⟨rfl, wsGo_le _ _ _ _ _ h⟩
      · trivial
    · exact .refl s
  · exact .refl s

theorem basicString_gives {t0 : Text} (hs : s.rest = '"' :: t0) : Gives basicString s fun _ t => Read 0 s t := by
  unfold basicString
  refine Gives.get ?_
  split
  · next x r h =>
    rw [hs] at h
    obtain ⟨t1, h1, h2⟩ := Haus.Sound.basicString_sound _ _ _ _ h
    exact ⟨rfl, by show r.length + 0 ≤ s.rest.length; rw [hs, h1, List.length_append]; omega⟩
  · trivial

theorem value_reads (fuel : Nat) : Reads (value fuel) 0 := fun s => by
  unfold value
  refine Gives.get ?_
  split
  · next x r h =>
    obtain ⟨t1, h1, h2⟩ := Haus.Sound.value_sound _ _ _ _ _ _ h
    exact ⟨rfl, by show r.length + 0 ≤ s.rest.length; rw [h1, List.length_append]; omega⟩
  · trivial

/-- `isNext c` says whether `c` is what comes next. -/
theorem isNext_gives (c : Char) (s : St) : Gives (isNext c) s fun b t => Read 0 s t ∧ (b = true → ∃ r, t.rest = c :: r) := by
  unfold isNext
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  split
  · next d r h => exact ⟨ht, fun hb => ⟨r, by rw [h, beq_iff_eq.mp hb]⟩⟩
  · exact ⟨ht, by simp⟩

theorem isNext_reads (c : Char) : Reads (isNext c) 0 := fun s => (isNext_gives c s).mono fun _ _ h => h.1

theorem adv_gives {k : Nat} (h : k ≤ s.rest.length) : Gives (adv k) s fun _ t => Read k s t :=
  (adv_read k s).mono fun _ _ ht => ht.mono (by omega)

theorem punct_reads (c : Char) : Reads (punct c) 1 := fun s => by
  unfold punct
  refine Gives.bind ((isNext_gives c s).mono fun b t ht => ?_)
  split
  · next hb =>
    obtain ⟨r, hr⟩ := ht.2 hb
    exact (adv_gives (by rw [hr]; simp)).mono fun _ _ hu => (ht.1.trans hu).mono (by omega)
  · trivial

theorem isSpread_gives (s : St) : Gives isSpread s fun b t => Read 0 s t ∧ (b = true → 3 ≤ t.rest.length) := by
  unfold isSpread
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  split
  · next r h => exact ⟨ht, fun _ => by rw [h]; simp⟩
  · exact ⟨ht, by simp⟩

theorem wordAt_cons {c : Char} {r : Text} (h : isStart c = true) : 1 ≤ (wordAt (c :: r)).length ∧ (wordAt (c :: r)).length ≤ (c :: r).length := by
  have hi : isIdentChar c = true := by simp only [isStart, isIdentChar, Bool.or_eq_true] at *; grind
  unfold wordAt
  simp only [h, ite_true, String.length_ofList, List.takeWhile_cons, hi, List.length_cons]
  have := (List.takeWhile_sublist (p := isIdentChar) (l := r)).length_le
  omega

theorem spreadName_reads : Reads spreadName 0 := fun s => by
  unfold spreadName
  refine Gives.get ?_
  split
  · dsimp only
    split
    · exact Gives.bind ((Reads.adv s).mono fun _ _ h => h)
    · split
      · trivial
      · split <;> trivial
  · trivial

theorem fieldKey_reads (w : String) : Reads (fieldKey w) 0 := fun s => by
  unfold fieldKey
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  dsimp only
  split
  · next r h => exact (basicString_gives h).mono fun _ _ hu => ht.trans hu
  · split
    · exact Gives.bind ((Reads.adv t).mono fun _ _ hu => ht.trans hu)
    · trivial
  · trivial

theorem upperName_reads (w : String) : Reads (upperName w) 1 := fun s => by
  unfold upperName
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  dsimp only
  split
  · next c r h =>
    split
    · next hc =>
      have := wordAt_cons (r := r) (show isStart c = true by simp [isStart, hc])
      rw [h]
      exact Gives.bind ((adv_gives (by rw [h]; exact this.2)).mono fun _ _ hu => (ht.trans hu).mono (by omega))
    · trivial
  · trivial

theorem attrArgs_reads (fuel start : Nat) : ∀ (n : Nat) (acc : Array Value), Reads (attrArgs fuel start n acc) 0 := by
  intro n
  induction n with
  | zero => intro acc s; trivial
  | succ n ih =>
    intro acc s
    unfold attrArgs
    refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
    split
    · split
      · trivial
      · exact Gives.bind ((Reads.adv t).mono fun _ _ hu => ht.trans hu)
    · trivial
    · refine Gives.bind ((value_reads fuel t).mono fun v u hu => Gives.bind ((ws_reads u).mono fun _ w hw => Gives.get ?_))
      split
      · exact Gives.bind ((Reads.adv w).mono fun _ x hx => (ih _ x).mono fun _ _ hy => (((ht.trans hu).trans hw).trans hx).trans hy)
      · exact Gives.bind ((Reads.adv w).mono fun _ x hx => ((ht.trans hu).trans hw).trans hx)
      · trivial

/-- Goes through a part made of parts that read, or fail. -/
macro "reads" : tactic => `(tactic| repeat' with_reducible first
  | exact Reads.pure | exact Reads.fail | exact Reads.failAt | exact Reads.expected | exact Reads.adv
  | exact ws_reads | exact isNext_reads _ | exact (punct_reads _).mono (by decide) | exact attrArgs_reads _ _ _ _ | exact value_reads _
  | assumption
  | refine Reads.get0 fun _ => ?_
  | refine Reads.bind0 ?_ fun _ => ?_
  | split
  | dsimp only)

theorem attributes_reads (fuel : Nat) : ∀ (n : Nat) (dep : Bool) (first : Option Nat), Reads (attributes fuel n dep first) 0 := by
  intro n
  induction n with
  | zero => intro _ _ s; trivial
  | succ n ih =>
    intro dep first
    have hm : ∀ a : Attr, Reads (modify fun s => { s with unknownAttrs := s.unknownAttrs.push a } : P Unit) 0 := fun _ s => ⟨rfl, Nat.le_refl _⟩
    unfold attributes
    reads
    all_goals first | exact ih _ _ | exact hm _

/-! ## Types -/

theorem weightOf_push (ts : Array TNode) (n : TNode) : weightOf (ts.push n) = weightOf ts + n.weight := by
  simp [weightOf]

/-- `t` is `s` with nodes added after its own. What is left of the text pays for them, two for each character, and for `k` more. -/
structure Grown (k : Nat) (s t : St) : Prop where
  longer : Longer s.ts t.ts
  size : s.ts.size ≤ t.ts.size
  paid : weightOf t.ts + 2 * t.rest.length + k ≤ weightOf s.ts + 2 * s.rest.length

theorem Read.grown {k : Nat} {s t : St} (h : Read k s t) : Grown (2 * k) s t :=
  ⟨by rw [h.ts]; exact .refl _, by rw [h.ts]; exact Nat.le_refl _, by rw [h.ts]; have := h.rest; omega⟩

theorem Grown.trans {k m : Nat} {s t u : St} (h : Grown k s t) (h' : Grown m t u) : Grown (k + m) s u :=
  ⟨h.longer.trans h'.longer, Nat.le_trans h.size h'.size, by have := h.paid; have := h'.paid; omega⟩

theorem Grown.mono {k m : Nat} {s t : St} (h : Grown k s t) (hm : m ≤ k) : Grown m s t := ⟨h.longer, h.size, by have := h.paid; omega⟩

/-- How deep a type is at most, inside `d` levels of brackets. -/
def deepest (d : Nat) : Nat := 2 * (maxNesting - d) + 1

/-- `v` is a new expression, the last of the nodes of `t`, all of whose nodes are new. -/
structure IsType (h : Nat) (s : St) (v : Nat) (t : St) : Prop where
  grown : Grown 1 s t
  size : t.ts.size = v + 1
  tree : TypeTree t.ts h s.ts.size v

/-- The parts `as` are new, one after the other, and are all the new nodes. -/
structure AreParts (h : Nat) (s : St) (as : List Nat) (t : St) : Prop where
  grown : Grown as.length s t
  tiles : Tiles (TypeTree t.ts h) as s.ts.size t.ts.size

theorem AreParts.nil {h : Nat} {s t : St} {k : Nat} (hr : Read k s t) : AreParts h s [] t :=
  ⟨(hr.grown).mono (by simp), by rw [hr.ts]; exact rfl⟩

theorem AreParts.append {h : Nat} {s t u : St} {as bs : List Nat} (h1 : AreParts h s as t) (h2 : AreParts h t bs u) : AreParts h s (as ++ bs) u :=
  ⟨by rw [List.length_append]; exact h1.grown.trans h2.grown, (h1.tiles.mono fun _ _ h => h.longer h2.grown.longer).append h2.tiles⟩

theorem AreParts.one {h k : Nat} {s t u : St} {v : Nat} (hr : Read k s t) (hv : IsType h t v u) : AreParts h s [v] u :=
  ⟨(hr.grown.trans hv.grown).mono (by simp), by rw [← hr.ts]; exact ⟨hv.tree, hv.size.symm⟩⟩

theorem AreParts.read {h k : Nat} {s t u : St} {as : List Nat} (h1 : AreParts h s as t) (hr : Read k t u) : AreParts h s as u :=
  ⟨(h1.grown.trans hr.grown).mono (by omega), by rw [hr.ts]; exact h1.tiles⟩

theorem AreParts.after {h k : Nat} {s t u : St} {as : List Nat} (hr : Read k s t) (h1 : AreParts h t as u) : AreParts h s as u :=
  ⟨(hr.grown.trans h1.grown).mono (by omega), by rw [← hr.ts]; exact h1.tiles⟩

/-- A node after its parts, whose weight and place in another are paid. -/
theorem pushT_gives {h : Nat} {s t : St} {as : List Nat} {n : TNode} (hp : AreParts h s as t) (hk : n.kids = as)
    (hw : weightOf t.ts + 2 * t.rest.length + n.weight + 1 ≤ weightOf s.ts + 2 * s.rest.length) : Gives (pushT n) t (IsType (h + 1) s) := by
  refine ⟨⟨hp.grown.longer.trans (.push _ _), ?_, ?_⟩, by simp, n, by simp, ?_⟩
  · have := hp.grown.size; simp; omega
  · show weightOf (t.ts.push n) + _ + _ ≤ _
    rw [weightOf_push]; show _ + 2 * t.rest.length + _ ≤ _; omega
  · rw [hk]; exact hp.tiles.mono fun _ _ h => h.longer (.push _ _)

/-- What `atoms`, `members` and `cases` give: new parts after those of `acc`, whose members and `k` more are paid for. -/
def Adds {γ : Type} (h k : Nat) (kids : γ → List Nat) (cost : γ → Nat) (s : St) (acc : Array γ) (out : Array γ) (t : St) : Prop :=
  ∃ new : List γ, out.toList = acc.toList ++ new ∧ AreParts h s (new.flatMap kids) t ∧
    weightOf t.ts + 2 * t.rest.length + (new.map cost).sum + k ≤ weightOf s.ts + 2 * s.rest.length

theorem Adds.none {γ : Type} {h k m : Nat} {kids : γ → List Nat} {cost : γ → Nat} {s t : St} {acc : Array γ} (hr : Read m s t) (hk : k ≤ 2 * m) :
    Adds h k kids cost s acc acc t :=
  ⟨[], by simp, .nil hr, by have := hr.grown.paid; simp; omega⟩

/-- One part more, then the others. -/
theorem Adds.cons {γ : Type} {h k : Nat} {kids : γ → List Nat} {cost : γ → Nat} {s t u : St} {acc out : Array γ} {x : γ}
    (hx : AreParts h s (kids x) t) (hc : weightOf t.ts + 2 * t.rest.length + cost x ≤ weightOf s.ts + 2 * s.rest.length)
    (ho : Adds h k kids cost t (acc.push x) out u) : Adds h k kids cost s acc out u := by
  obtain ⟨new, h1, h2, h3⟩ := ho
  refine ⟨x :: new, by simp [h1], by rw [List.flatMap_cons]; exact hx.append h2, ?_⟩
  simp only [List.map_cons, List.sum_cons]; omega

def TypeOk (n : Nat) : Prop := ∀ d s, d ≤ maxNesting → Gives (type n d) s (IsType (deepest d + 1) s)
def AtomOk (n : Nat) : Prop := ∀ d s, d ≤ maxNesting → Gives (atom n d) s (IsType (deepest d) s)
def AtomsOk (n : Nat) : Prop := ∀ d acc s, d ≤ maxNesting → Gives (atoms n d acc) s (Adds (deepest d) 0 (fun a => [a]) (fun _ => 1) s acc)
def RecordOk (n : Nat) : Prop := ∀ d c s, d ≤ maxNesting → Gives (record n d c) s (IsType (deepest d + 2) s)
def MembersOk (n : Nat) : Prop := ∀ d ms s, d ≤ maxNesting → Gives (members n d ms) s (Adds (deepest d + 1) 2 Mem.kids (fun m => 1 + m.kids.length) s ms)
def VariantOk (n : Nat) : Prop := ∀ d c o s, d ≤ maxNesting → Gives (variant n d c o) s (IsType (deepest d + 2) s)
def CasesOk (n : Nat) : Prop := ∀ d as s, d ≤ maxNesting → Gives (cases n d as) s (Adds (deepest d + 1) 2 Alt.kids (fun a => 1 + a.kids.length) s as)

theorem flatMap_one (as : List Nat) : as.flatMap (fun a => [a]) = as := by induction as <;> simp_all

theorem sum_ones {γ : Type} (as : List γ) : (as.map fun _ => 1).sum = as.length := by induction as <;> simp_all; omega

theorem isUpper_start {c : Char} (h : isUpper c = true) : isStart c = true := by simp [isStart, h]

theorem type_step {n : Nat} (h1 : AtomsOk n) (h2 : AtomOk n) : TypeOk (n + 1) := by
  intro d s hd
  unfold type
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  dsimp only
  split
  · next hu =>
    cases hr : t.rest with
    | nil => rw [hr] at hu; simp at hu
    | cons c r =>
      have hw := wordAt_cons (r := r) (isUpper_start (c := c) (by simpa [hr] using hu))
      refine Gives.bind ((adv_gives (by rw [hr]; exact hw.2)).mono fun _ u hu => Gives.bind ((h1 d #[] u hd).mono fun as w hs => ?_))
      obtain ⟨new, e, hp, hc⟩ := hs
      rw [flatMap_one] at hp
      rw [sum_ones] at hc
      simp at e
      have hp' := hp.after (ht.trans hu)
      refine pushT_gives hp' (by simpa [TNode.kids] using e) ?_
      have := (ht.trans hu).grown.paid
      have e2 : as.size = new.length := by rw [← e]; simp
      simp only [TNode.weight]; omega
  · exact (h2 d t hd).mono fun v u hu => ⟨(ht.grown.trans hu.grown).mono (by omega), hu.size, by rw [← ht.ts]; exact hu.tree.deeper (by omega)⟩

theorem atoms_step {n : Nat} (h1 : AtomsOk n) (h2 : AtomOk n) : AtomsOk (n + 1) := by
  intro d acc s hd
  unfold atoms
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  split
  · refine Gives.bind ((h2 d t hd).mono fun v u hv => (h1 d (acc.push v) u hd).mono fun as w hw => ?_)
    refine Adds.cons (x := v) (AreParts.one ht hv) ?_ hw
    have := ht.grown.paid; have := hv.grown.paid; omega
  · exact Adds.none ht (by omega)

/-- A leaf that reads a word. -/
theorem word_gives {n : TNode} {h : Nat} {s t : St} {c : Char} {r : Text} (ht : Read 0 s t) (hr : t.rest = c :: r) (hc : isStart c = true)
    (hk : n.kids = []) (hw : n.weight = 1) : Gives (adv (wordAt t.rest).length >>= fun _ => pushT n) t (IsType (h + 1) s) := by
  have hl := wordAt_cons (r := r) hc
  rw [← hr] at hl
  refine Gives.bind ((adv_gives hl.2).mono fun _ u hu => pushT_gives (.nil (ht.trans hu)) hk ?_)
  have := (ht.trans hu).grown.paid; omega

theorem typeDeeper_gives (d o : Nat) (s : St) : Gives (typeDeeper d o) s fun _ t => t = s ∧ d + 1 ≤ maxNesting := by
  unfold typeDeeper
  split
  · trivial
  · next h => exact ⟨rfl, by omega⟩

theorem deepest_succ {d : Nat} (h : d + 1 ≤ maxNesting) : deepest (d + 1) + 2 = deepest d := by unfold deepest; omega

/-- What stands in brackets, the first of them read here. -/
theorem inner_gives {x : P Nat} {s t : St} {d o : Nat} {c : Char} {r : Text} (ht : Read 0 s t) (hr : t.rest = c :: r)
    (hx : ∀ u, d + 1 ≤ maxNesting → Gives x u (IsType (deepest (d + 1) + 2) u)) :
    Gives (typeDeeper d o >>= fun _ => adv 1 >>= fun _ => x) t (IsType (deepest d) s) := by
  refine Gives.bind ((typeDeeper_gives d o t).mono ?_)
  rintro _ _ ⟨rfl, hd⟩
  refine Gives.bind ((adv_gives (by rw [hr]; simp)).mono fun _ u hu => (hx u hd).mono fun v w hv => ?_)
  rw [deepest_succ hd] at hv
  have hr := ht.trans hu
  exact ⟨(hr.grown.trans hv.grown).mono (by omega), hv.size, by rw [← hr.ts]; exact hv.tree⟩

theorem atom_step {n : Nat} (h1 : TypeOk n) (h2 : RecordOk n) (h3 : VariantOk n) : AtomOk (n + 1) := by
  intro d s hd
  unfold atom
  refine Gives.bind ((ws_reads s).mono fun _ t ht => Gives.get ?_)
  split
  · next c r hr =>
    dsimp only
    split
    · next hc => exact word_gives ht hr (isUpper_start hc) rfl rfl
    split
    · refine Gives.bind ((Reads.adv t).mono fun _ u hu => Gives.bind ((ws_reads u).mono fun _ w hw => Gives.get ?_))
      have hw := (ht.trans hu).trans hw
      split
      · next r' hr' => exact inner_gives hw hr' fun x hx => h2 _ _ x hx
      · next r' hr' => exact inner_gives hw hr' fun x hx => h3 _ _ _ x hx
      · trivial
    split
    · trivial
    split
    · next hc => exact word_gives ht hr (by simp only [Bool.and_eq_true] at hc; simp [isStart, hc.1]) rfl rfl
    split
    · refine inner_gives ht hr fun x hx => Gives.bind ((h1 _ x hx).mono fun v u hv => Gives.bind ((punct_reads _ u).mono fun _ w hw => ?_))
      exact ⟨(hv.grown.trans hw.grown).mono (by omega), by rw [hw.ts]; exact hv.size, by rw [hw.ts]; exact hv.tree.deeper (by omega)⟩
    split
    · exact inner_gives ht hr fun x hx => h2 _ _ x hx
    split
    · exact inner_gives ht hr fun x hx => h3 _ _ _ x hx
    · trivial
  · trivial

theorem record_step {n : Nat} (h : MembersOk n) : RecordOk (n + 1) := by
  intro d c s hd
  unfold record
  refine Gives.bind ((isNext_reads _ s).mono fun b t ht => ?_)
  split
  · trivial
  · refine Gives.bind ((h d #[] t hd).mono fun ms u hu => ?_)
    obtain ⟨new, e, hp, hc⟩ := hu
    simp at e
    refine pushT_gives (hp.after ht) (by simp [TNode.kids, e]) ?_
    have := ht.grown.paid
    simp only [TNode.weight, e]; omega

theorem variant_step {n : Nat} (h : CasesOk n) : VariantOk (n + 1) := by
  intro d c o s hd
  unfold variant
  refine Gives.bind ((isNext_reads _ s).mono fun b t ht => ?_)
  have key : ∀ u, Read 0 s u → Gives (cases n d #[] >>= fun as => pushT (.variant c as o)) u (IsType (deepest d + 2) s) := fun u hu => by
    refine Gives.bind ((h d #[] u hd).mono fun ms w hw => ?_)
    obtain ⟨new, e, hp, hc⟩ := hw
    simp at e
    refine pushT_gives (hp.after hu) (by simp [TNode.kids, e]) ?_
    have := hu.grown.paid
    simp only [TNode.weight, e]; omega
  split
  · refine Gives.bind ((Reads.adv t).mono fun _ u hu => Gives.bind ((isNext_reads _ u).mono fun _ v hv => ?_))
    split
    · trivial
    · exact key v ((ht.trans hu).trans hv)
  · exact key t ht

/-- After `isNext c` said yes, `adv 1` reads `c`. -/
theorem next_adv {c : Char} {k : Nat} {s t : St} (ht : Read k s t ∧ (true = true → ∃ r, t.rest = c :: r)) : Gives (adv 1) t fun _ u => Read (k + 1) s u := by
  obtain ⟨r, hr⟩ := ht.2 rfl
  exact (adv_gives (by rw [hr]; simp)).mono fun _ _ hu => ht.1.trans hu

/-- A member that is read, its types new. -/
def IsMember {γ : Type} (h : Nat) (kids : γ → List Nat) (s : St) (x : γ) (t : St) : Prop :=
  AreParts h s (kids x) t ∧ weightOf t.ts + 2 * t.rest.length + (1 + (kids x).length) ≤ weightOf s.ts + 2 * s.rest.length

theorem IsMember.read {γ : Type} {h k : Nat} {kids : γ → List Nat} {s t u : St} {x : γ} (hx : IsMember h kids s x t) (hr : Read k t u) : IsMember h kids s x u :=
  ⟨hx.1.read hr, by have := hr.grown.paid; have := hx.2; omega⟩

theorem spread_gives {γ δ : Type} {h : Nat} {kids : γ → List Nat} {f : String × Nat → γ} (hf : ∀ x, kids (f x) = []) {s t : St} (hr : Read 0 s t) (h3 : 3 ≤ t.rest.length)
    {g : γ → P δ} {Q : δ → St → Prop} (hg : ∀ m w, IsMember h kids s m w → Gives (g m) w Q) :
    Gives (adv 3 >>= fun _ => spreadName >>= fun x => Pure.pure (f x) >>= g) t Q := by
  refine Gives.bind ((adv_gives h3).mono fun _ u hu => Gives.bind ((spreadName_reads u).mono fun x w hw => ?_))
  have := (hr.trans hu).trans hw
  refine hg _ _ ⟨by rw [hf]; exact .nil this, ?_⟩
  have := this.grown.paid
  rw [hf]; simp only [List.length_nil]; omega

theorem members_step {n : Nat} (h1 : TypeOk n) (h2 : MembersOk n) : MembersOk (n + 1) := by
  intro d ms s hd
  have after : ∀ m w, IsMember (deepest d + 1) Mem.kids s m w → Gives (do
      if ← isNext ',' then adv 1; members n d (ms.push m)
      else if ← isNext '}' then adv 1; return ms.push m
      else expected "',' or '}'") w (Adds (deepest d + 1) 2 Mem.kids (fun m => 1 + m.kids.length) s ms) := by
    intro m w hw
    refine Gives.bind ((isNext_gives _ w).mono fun b x hx => ?_)
    split
    · refine Gives.bind ((Reads.adv x).mono fun _ y hy => (h2 d (ms.push m) y hd).mono fun out z hz => ?_)
      have := (hw.read hx.1).read hy
      exact Adds.cons this.1 this.2 hz
    · refine Gives.bind ((isNext_gives _ x).mono fun b y hy => ?_)
      split
      · next hb =>
        subst hb
        refine Gives.bind ((next_adv hy).mono fun _ z hz => Gives.pure ?_)
        have := hw.read hx.1
        exact Adds.cons this.1 this.2 (Adds.none hz (by omega))
      · trivial
  unfold members
  refine Gives.bind ((isNext_gives _ s).mono fun b t ht => ?_)
  split
  · next hb => subst hb; exact Gives.bind ((next_adv ht).mono fun _ u hu => Adds.none hu (by omega))
  · refine Gives.bind ((attributes_reads n n _ _ t).mono fun p u hu => ?_)
    have hr := ht.1.trans hu
    dsimp only
    refine Gives.bind ((isSpread_gives u).mono fun b w hw => ?_)
    have hw' := hr.trans hw.1
    split
    · next hb =>
      have h3 := hw.2 hb
      split
      · trivial
      · exact spread_gives (f := fun x => Mem.spread x.1 x.2) (fun _ => rfl) hw' h3 after
    · refine Gives.bind ((fieldKey_reads _ w).mono fun k x hx => Gives.bind ((isNext_gives _ x).mono fun b y hy => ?_))
      have hy' := (hw'.trans hx).trans hy.1
      have key : ∀ z, Read 0 s z → Gives (punct ':' >>= fun _ => type n d >>= fun t => Pure.pure (Mem.field k b t p.1) >>= fun m => (do
          if ← isNext ',' then adv 1; members n d (ms.push m)
          else if ← isNext '}' then adv 1; return ms.push m
          else expected "',' or '}'")) z (Adds (deepest d + 1) 2 Mem.kids (fun m => 1 + m.kids.length) s ms) := fun z hz => by
        refine Gives.bind ((punct_reads _ z).mono fun _ a ha => Gives.bind ((h1 d a hd).mono fun v c hc => after _ _ ⟨AreParts.one (hz.trans ha) hc, ?_⟩))
        have := (hz.trans ha).grown.paid; have := hc.grown.paid
        simp only [Mem.kids, List.length_singleton]; omega
      split
      · exact Gives.bind ((Reads.adv y).mono fun _ z hz => key z (hy'.trans hz))
      · exact key y hy'

theorem cases_step {n : Nat} (h1 : AtomsOk n) (h2 : CasesOk n) : CasesOk (n + 1) := by
  intro d as s hd
  have after : ∀ a w, IsMember (deepest d + 1) Alt.kids s a w → Gives (do
      if ← isNext '>' then adv 1; return as.push a
      punct '|'
      if ← isNext '>' then expected "a tag or ...Name after '|'"
      cases n d (as.push a)) w (Adds (deepest d + 1) 2 Alt.kids (fun a => 1 + a.kids.length) s as) := by
    intro m w hw
    refine Gives.bind ((isNext_gives _ w).mono fun b x hx => ?_)
    split
    · next hb =>
      subst hb
      refine Gives.bind ((next_adv hx).mono fun _ z hz => Gives.pure ?_)
      exact Adds.cons hw.1 hw.2 (Adds.none hz (by omega))
    · refine Gives.bind ((punct_reads _ x).mono fun _ y hy => Gives.bind ((isNext_reads _ y).mono fun b z hz => ?_))
      split
      · trivial
      · refine (h2 d (as.push m) z hd).mono fun out a ha => ?_
        have := ((hw.read hx.1).read hy).read hz
        exact Adds.cons this.1 this.2 ha
  unfold cases
  refine Gives.bind ((isNext_gives _ s).mono fun b t ht => ?_)
  split
  · next hb => subst hb; exact Gives.bind ((next_adv ht).mono fun _ u hu => Adds.none hu (by omega))
  · refine Gives.bind ((attributes_reads n n _ _ t).mono fun p u hu => ?_)
    have hr := ht.1.trans hu
    dsimp only
    refine Gives.bind ((isSpread_gives u).mono fun b w hw => ?_)
    have hw' := hr.trans hw.1
    split
    · next hb =>
      have h3 := hw.2 hb
      split
      · trivial
      · exact spread_gives (f := fun x => Alt.spread x.1 x.2) (fun _ => rfl) hw' h3 after
    · refine Gives.bind ((upperName_reads _ w).mono fun k x hx => Gives.bind ((h1 d #[] x hd).mono fun ts y hy => after _ _ ?_))
      obtain ⟨new, e, hp, hc⟩ := hy
      rw [flatMap_one] at hp
      rw [sum_ones] at hc
      simp at e
      have hp' := hp.after (hw'.trans hx)
      refine ⟨⟨?_, ?_⟩, ?_⟩
      · simpa [Alt.kids, e] using hp'.grown
      · simpa [Alt.kids, e] using hp'.tiles.mono fun _ _ h => h.deeper (by omega)
      · have := (hw'.trans hx).grown.paid
        simp only [Alt.kids, e]; omega

theorem type_all : ∀ n, TypeOk n ∧ AtomsOk n ∧ AtomOk n ∧ RecordOk n ∧ MembersOk n ∧ VariantOk n ∧ CasesOk n := by
  intro n
  induction n with
  | zero =>
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · intro _ _ _; unfold type; trivial
    · intro _ _ _ _; unfold atoms; trivial
    · intro _ _ _; unfold atom; trivial
    · intro _ _ _ _; unfold record; trivial
    · intro _ _ _ _; unfold members; trivial
    · intro _ _ _ _ _; unfold variant; trivial
    · intro _ _ _ _; unfold cases; trivial
  | succ n ih =>
    obtain ⟨h1, h2, h3, h4, h5, h6, h7⟩ := ih
    exact ⟨type_step h2 h3, atoms_step h2 h3, atom_step h1 h4 h6, record_step h5, members_step h1 h5, variant_step h7, cases_step h2 h7⟩

end Parse

/-- How deep the nodes of a type definition are at most: 128 levels of brackets, each around a name with arguments. -/
def maxDepth : Nat := 258

/-- The body of a type definition: one expression, all of it. -/
structure IsBody (ts : Array TNode) : Prop where
  pos : 0 < ts.size
  tree : TypeTree ts maxDepth 0 (ts.size - 1)

/-- The bodies of the types of a file are as the parser gives them. -/
def File.Parsed (f : File) : Prop := ∀ td, Def.type td ∈ f.defs → IsBody td.body

namespace Parse

theorem Gives.any {α : Type} {s : St} (x : P α) : Gives x s fun _ _ => True := by unfold Gives; split <;> trivial

/-- After any part. -/
theorem Gives.after {α β : Type} {s : St} {x : P α} {f : α → P β} {Q : β → St → Prop} (h : ∀ a t, Gives (f a) t Q) : Gives (x >>= f) s Q :=
  Gives.bind ((Gives.any x).mono fun a t _ => h a t)

/-- A definition as the parser gives it. -/
def IsDef (d : Def) : Prop := ∀ td, d = .type td → IsBody td.body

theorem typeDef_body (n off : Nat) (dep : Bool) (s : St) : Gives (typeDef n off dep) s fun d _ => IsDef d := by
  unfold typeDef
  refine Gives.after fun nm _ => Gives.after fun ps _ => Gives.after fun _ _ => Gives.after fun _ u => Gives.get ?_
  dsimp only
  have hm : Gives (modify fun s => { s with ts := #[] } : P Unit) u (fun _ t => t.ts = #[]) := rfl
  refine Gives.bind (hm.mono fun _ v hv => ?_)
  refine Gives.bind (((type_all n).1 0 v (by decide)).mono fun x w hw => ?_)
  have hg : Gives (modifyGet fun s => (s.ts, { s with ts := #[] }) : P (Array TNode)) w (fun b _ => b = w.ts) := rfl
  refine Gives.bind (hg.mono fun b _ hb => ?_)
  subst hb
  have hb : IsBody w.ts := ⟨by rw [hw.size]; omega, by
    have := hw.tree; rw [hv] at this
    rw [hw.size]; exact this⟩
  refine Gives.after fun _ _ => Gives.get ?_
  refine Gives.after fun b _ => ?_
  split
  · refine Gives.after fun _ _ => Gives.after fun _ _ => ?_
    rintro td h; cases h; exact hb
  · rintro td h; cases h; exact hb

theorem fnDef_def (n off : Nat) (s : St) : Gives (fnDef n off) s fun d _ => IsDef d := by
  unfold fnDef
  refine Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => ?_
  split
  · exact Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => fun _ h => nomatch h
  · exact Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => fun _ h => nomatch h

theorem patDef_def (n off : Nat) (s : St) : Gives (patDef n off) s fun d _ => IsDef d := by
  unfold patDef
  refine Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => ?_
  split
  · exact Gives.after fun _ _ => Gives.after fun _ _ => fun _ h => nomatch h
  · exact fun _ h => nomatch h

theorem charsDef_def (n off : Nat) (s : St) : Gives (charsDef n off) s fun d _ => IsDef d := by
  unfold charsDef
  exact Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => Gives.after fun _ _ => fun _ h => nomatch h

theorem items_parsed (n : Nat) : ∀ (k : Nat) (f : File) (s : St), f.Parsed → Gives (items n k f) s fun g _ => g.Parsed := by
  intro k
  induction k with
  | zero => intro _ _ _; trivial
  | succ k ih =>
    intro f s hf
    have push : ∀ d : Def, IsDef d → File.Parsed { f with defs := f.defs.push d } := fun d hd td h => by
      rcases Array.mem_push.mp h with h | h
      · exact hf td h
      · exact hd td h.symm
    unfold items
    refine Gives.after fun _ _ => Gives.get ?_
    split
    · exact hf
    refine Gives.after fun _ _ => Gives.after fun _ _ => Gives.get ?_
    dsimp only
    split
    · exact Gives.after fun _ _ => Gives.bind ((typeDef_body _ _ _ _).mono fun d _ hd => ih _ _ (push d hd))
    split
    · trivial
    split
    · split
      · trivial
      · exact Gives.after fun _ _ => Gives.after fun i _ => ih _ _ hf
    split
    · exact Gives.after fun _ _ => Gives.bind ((fnDef_def _ _ _).mono fun d _ hd => ih _ _ (push d hd))
    split
    · exact Gives.after fun _ _ => Gives.bind ((patDef_def _ _ _).mono fun d _ hd => ih _ _ (push d hd))
    split
    · exact Gives.after fun _ _ => Gives.bind ((charsDef_def _ _ _).mono fun d _ hd => ih _ _ (push d hd))
    · trivial

end Parse

theorem parseFrom_parsed {t : Text} {o : Nat} {f : File} (h : parseFrom t o = .ok f) : f.Parsed := by
  have key := Parse.items_parsed (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o } (fun _ h => absurd h (by simp))
  unfold Parse.Gives at key
  unfold parseFrom at h
  by_cases hs : Parse.startsWith "#haus".toList t = true
  · rw [ite_eq_left hs] at h; cases h
  · rw [ite_eq_right hs] at h
    dsimp only at h
    generalize Parse.items (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o } = x at h key
    cases x with
    | error e s => cases h
    | ok g s =>
      dsimp only at h key
      split at h
      · cases h
      · injection h with h; subst h; exact key

/-- **Every file that is read has its types in trees**: the parts of each before it, all of them one expression. -/
theorem parse_parsed {t : Text} {f : File} (h : parse t = .ok f) : f.Parsed := by
  unfold parse at h
  split at h
  · exact parseFrom_parsed h
  · exact parseFrom_parsed h

end Haus.Compiled
