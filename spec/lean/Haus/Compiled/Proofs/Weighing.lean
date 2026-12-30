import Haus.Compiled.Proofs.Reading
import Haus.Compiled.Decode
import Haus.Linear.Leaves

/-!
# What a file holds is at most a constant times its text (core §14, "The work of loading")

`File.weight` counts what loading goes through: every definition, parameter,
node, member, argument, condition, binder, example, imported name and unknown
attribute written in a file, and the characters of its strings and of the
values of its examples. `parse_weighs`: it is at most eight for each character
of the text, and one.

The parser is taken as it is. `At c x w s` says that the part `x`, run from the
state `s` with `c` credits, leaves enough for its answer `a` to have `w a`: a
character that is read gives eight credits, and what the parser gathers in its
state (`St.credit`) and in its answers is paid from them.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

/-! ## Weights -/

/-- The weights of all the elements. -/
def sumOf {α : Type} (f : α → Nat) (xs : Array α) : Nat := (xs.toList.map f).sum

theorem sumOf_push {α : Type} (f : α → Nat) (xs : Array α) (x : α) : sumOf f (xs.push x) = sumOf f xs + f x := by simp [sumOf]
theorem sumOf_empty {α : Type} (f : α → Nat) : sumOf f #[] = 0 := rfl
theorem sumOf_one {α : Type} (f : α → Nat) (x : α) : sumOf f #[x] = f x := by simp [sumOf]

def ELit.weight : ELit → Nat
  | .num _ => 1
  | .str s => 1 + s.length

def ENode.weight : ENode → Nat
  | .str s => 1 + s.length
  | .dflt _ d => 1 + d.weight
  | .len as | .has as | .call _ as => 1 + as.size
  | .set _ ls => 1 + sumOf ELit.weight ls
  | _ => 1

def Exp.weight (e : Exp) : Nat := sumOf ENode.weight e

def PNode.weight : PNode → Nat
  | .lit s => 1 + s.length
  | .range a b => 1 + a.length + b.length
  | .seq ps | .alt ps => 1 + ps.size
  | .cap _ _ (some (lo, hi)) => 1 + lo.weight + hi.weight
  | _ => 1

def Pat.weight (p : Pat) : Nat := sumOf PNode.weight p

/-- A text of a rule, if it is there. -/
def textWeight : Option String → Nat
  | some s => 1 + s.length
  | none => 0

def CondBody.weight : CondBody → Nat
  | .is _ p => p.weight
  | .expr e => e.weight

def Cond.weight (c : Cond) : Nat := 1 + c.body.weight + textWeight c.msg

mutual
def Binder.weight : Binder → Nat
  | .mk _ subs => 1 + subsWeight subs
def subsWeight : List Sub → Nat
  | [] => 0
  | s :: ss => s.weight + subsWeight ss
def Sub.weight : Sub → Nat
  | .skip | .name _ => 1
  | .bind b => 1 + b.weight
end

def Clause.weight : Clause → Nat
  | .case b cs _ => 1 + b.weight + sumOf Cond.weight cs
  | .tag p m _ => 1 + p.weight + textWeight m

/-- An example: itself, and the values and characters that decoding it meets. -/
def Example.weight (e : Example) : Nat := 1 + (measure e.value).1 + (measure e.value).2

def Rule.weight (r : Rule) : Nat := 1 + r.source.length + sumOf Clause.weight r.clauses + sumOf Example.weight r.examples

def ruleWeight : Option Rule → Nat
  | some r => r.weight
  | none => 0

def CItem.weight : CItem → Nat
  | .char s => 1 + s.length
  | .range a b => 1 + a.length + b.length
  | .name _ => 1

def Def.weight : Def → Nat
  | .type d => 1 + d.params.size + weightOf d.body + ruleWeight d.rule
  | .chars _ _ items => 1 + sumOf CItem.weight items
  | .fn _ _ ps e => 1 + ps.size + e.weight
  | .pat _ _ p cs => 1 + p.weight + sumOf Cond.weight cs

/-- What a file holds. -/
def File.weight (f : File) : Nat := 1 + sumOf Def.weight f.defs + sumOf (fun i : Import => 1 + i.names.size) f.imports + f.unknownAttrs.size

namespace Parse

/-! ## Credits -/

/-- What has been gathered. -/
def St.kept (s : St) : Nat := Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size

/-- What a state is worth: eight for each character left, and what has been gathered. -/
def St.credit (s : St) : Nat := 8 * s.rest.length + s.kept

/-- From `s` with `c` credits, `x` leaves `w a` with its answer `a`; and `I` holds then. -/
def At {α : Type} (c : Nat) (x : P α) (w : α → Nat) (s : St) (I : α → St → Prop := fun _ _ => True) : Prop :=
  Gives x s fun a t => t.credit + w a ≤ s.credit + c ∧ I a t

variable {α β : Type} {c c0 : Nat} {s : St} {w : α → Nat} {v : α → Nat} {u : β → Nat} {I : α → St → Prop}

theorem At.pure {a : α} (h : w a ≤ c) : At c (Pure.pure a) w s := ⟨by omega, trivial⟩
theorem At.fail {k : Code} {r : String} {I : α → St → Prop} : At c (Parse.fail k r : P α) w s I := trivial
theorem At.failAt {k : Code} {r : String} {o : Nat} {I : α → St → Prop} : At c (Parse.failAt k r o : P α) w s I := trivial
theorem At.expected {m : String} {k : Code} {I : α → St → Prop} : At c (Parse.expected m k : P α) w s I := trivial
theorem At.get {f : St → P β} (h : At c (f s) u s) : At c (MonadState.get >>= f) u s := h

theorem At.bind {x : P α} {f : α → P β} (hx : At c0 x v s I) (h0 : c0 ≤ c) (hf : ∀ a t, I a t → At (v a + (c - c0)) (f a) u t) : At c (x >>= f) u s :=
  Gives.bind <| Gives.mono hx fun a t h => (hf a t h.2).mono fun _ _ h' => ⟨by have := h.1; have := h'.1; omega, trivial⟩

/-- A part that ends with the answer of `x`. -/
theorem At.last {x : P α} (hx : At c0 x v s I) (h0 : c0 ≤ c) (hw : ∀ a, w a ≤ v a + (c - c0)) : At c x w s :=
  Gives.mono hx fun a t h => ⟨by have := h.1; have := hw a; omega, trivial⟩

/-- A part that only reads. -/
theorem ofRest {x : P α} (h : Gives x s fun _ t => t.rest.length ≤ s.rest.length ∧ t.es = s.es ∧ t.ps = s.ps ∧ t.ts = s.ts ∧ t.unknownAttrs = s.unknownAttrs) : At 0 x (fun _ => 0) s :=
  Gives.mono h fun _ t ht => ⟨by obtain ⟨h1, h2, h3, h4, h5⟩ := ht; simp only [St.credit, St.kept, h2, h3, h4, h5]; omega, trivial⟩

theorem ws_at : At 0 ws (fun _ => 0) s := by
  refine ofRest ?_
  unfold ws
  refine Gives.get ?_
  split
  · split
    · split
      · next r o h => exact ⟨wsGo_le _ _ _ _ _ h, rfl, rfl, rfl, rfl⟩
      · trivial
    · exact ⟨Nat.le_refl _, rfl, rfl, rfl, rfl⟩
  · exact ⟨Nat.le_refl _, rfl, rfl, rfl, rfl⟩

theorem adv_any {k : Nat} : At 0 (adv k) (fun _ => 0) s :=
  ofRest ⟨by show (s.rest.drop k).length ≤ _; rw [List.length_drop]; omega, rfl, rfl, rfl, rfl⟩

/-- Going on where there is something to go over. -/
theorem adv_some {k : Nat} (hk : 1 ≤ k) (hr : 1 ≤ s.rest.length) : At 0 (adv k) (fun _ => 8) s :=
  ⟨by show 8 * (s.rest.drop k).length + s.kept + 8 ≤ 8 * s.rest.length + s.kept + 0; rw [List.length_drop]; omega, trivial⟩

theorem adv_word {ch : Char} {r : Text} (hr : s.rest = ch :: r) (hc : isStart ch = true) : At 0 (adv (wordAt s.rest).length) (fun _ => 8) s := by
  have h := wordAt_cons (r := r) hc
  rw [← hr] at h
  exact adv_some h.1 (by rw [hr]; simp)

theorem isNext_at {ch : Char} : At 0 (isNext ch) (fun _ => 0) s fun b t => b = true → 1 ≤ t.rest.length := by
  unfold isNext
  refine Gives.bind (Gives.mono ws_at fun _ t ht => Gives.get ?_)
  split
  · next d r h => exact ⟨ht.1, fun _ => by rw [h]; simp⟩
  · exact ⟨ht.1, by simp⟩

theorem punct_at {ch : Char} : At 0 (punct ch) (fun _ => 8) s := by
  unfold punct
  refine At.bind isNext_at (Nat.le_refl _) fun b t h => ?_
  split
  · next hb => exact adv_some (Nat.le_refl _) (h hb)
  · trivial

theorem startsWith_length : ∀ (w t : Text), startsWith w t = true → w.length ≤ t.length
  | [], _, _ => Nat.zero_le _
  | _ :: _, [], h => by cases h
  | a :: w, b :: t, h => by
    simp only [startsWith, Bool.and_eq_true] at h
    have := startsWith_length w t h.2
    simp only [List.length_cons]; omega

theorem hasWord_length {k : String} {t : Text} (h : hasWord k t = true) : k.length ≤ t.length := by
  simp only [hasWord, Bool.and_eq_true] at h
  have := startsWith_length _ _ h.1
  rwa [String.length_toList] at this

theorem isWord_at {k : String} : At 0 (isWord k) (fun _ => 0) s fun b t => b = true → k.length ≤ t.rest.length := by
  unfold isWord
  exact Gives.bind (Gives.mono ws_at fun _ t ht => Gives.get ⟨ht.1, hasWord_length⟩)

theorem keyword_at {k : String} : At 0 (keyword k) (fun _ => 0) s := by
  unfold keyword
  refine At.bind isWord_at (Nat.le_refl _) fun b t h => ?_
  split
  · exact adv_any
  · trivial

theorem isDots_at : At 0 isDots (fun _ => 0) s := by
  unfold isDots
  refine Gives.bind (Gives.mono ws_at fun _ t ht => Gives.get ?_)
  split <;> exact ⟨ht.1, trivial⟩

theorem isSpread_at : At 0 isSpread (fun _ => 0) s fun b t => b = true → 3 ≤ t.rest.length := by
  unfold isSpread
  refine Gives.bind (Gives.mono ws_at fun _ t ht => Gives.get ?_)
  split
  · next r h => exact ⟨ht.1, fun _ => by rw [h]; simp⟩
  · exact ⟨ht.1, by simp⟩

theorem lower_start {ch : Char} (h : isLowerStart ch = true) : isStart ch = true := by simp [isStart, h]

theorem name_at {m : String} : At 0 (name m) (fun _ => 8) s := by
  unfold name
  refine At.bind ws_at (Nat.le_refl _) fun _ t _ => At.get ?_
  dsimp only
  split
  · next ch r h =>
    split
    · next hc =>
      split
      · exact At.bind (adv_word h (lower_start hc)) (Nat.le_refl _) fun _ _ _ => .pure (Nat.le_refl _)
      · trivial
    · trivial
  · trivial

theorem upperName_at {m : String} : At 0 (upperName m) (fun _ => 8) s := by
  unfold upperName
  refine At.bind ws_at (Nat.le_refl _) fun _ t _ => At.get ?_
  dsimp only
  split
  · next ch r h =>
    split
    · next hc => exact At.bind (adv_word h (isUpper_start hc)) (Nat.le_refl _) fun _ _ _ => .pure (Nat.le_refl _)
    · trivial
  · trivial

/-! ## Numbers and strings -/

theorem escape_pos {e : Text} {ch : Char} (h : Grammar.Escape e ch) : 1 ≤ e.length := by cases h <;> simp

theorem chars_length {ok : Char → Prop} {raw t : Text} (h : Grammar.Chars ok raw t) : t.length ≤ raw.length := by
  induction h with
  | nil => exact Nat.le_refl _
  | char => simp only [List.length_cons]; omega
  | escape e ch raw t he _ ih => have := escape_pos he; simp only [List.length_cons, List.length_append]; omega

/-- A string has two characters fewer than its literal, at least. -/
theorem basicString_length {L : Limits} {raw : Text} {x : String} (h : Grammar.BasicString L raw x) : x.length + 2 ≤ raw.length := by
  cases h with
  | mk raw t hc _ => have := chars_length hc; simp only [String.length_ofList, List.length_append, List.length_cons, List.length_nil]; omega

theorem basicString_at {r : Text} (hs : s.rest = '"' :: r) : At 0 basicString (fun x => 8 * (x.length + 2)) s := by
  unfold basicString
  refine At.get ?_
  split
  · next x r' h =>
    rw [hs] at h
    obtain ⟨t1, h1, h2⟩ := Haus.Sound.basicString_sound _ _ _ _ h
    have h3 := basicString_length h2
    have h4 := congrArg List.length h1
    rw [List.length_append] at h4
    refine ⟨?_, trivial⟩
    show 8 * r'.length + s.kept + 8 * (x.length + 2) ≤ 8 * s.rest.length + s.kept + 0
    rw [hs, h4]; omega
  · trivial

theorem str_at : At 0 str (fun x => 8 * (x.length + 2)) s := by
  unfold str
  refine At.bind ws_at (Nat.le_refl _) fun _ t _ => At.get ?_
  split
  · next r h => exact basicString_at h
  · trivial

theorem sepTail_le {p : Char → Bool} (t : Text) : (Parser.sepTail p t).1.length + (Parser.sepTail p t).2.length = t.length := by
  fun_induction Parser.sepTail p t <;> simp_all <;> omega

theorem digits_le {p : Char → Bool} {t ds r : Text} (h : Parser.digits p t = some (ds, r)) : 1 ≤ ds.length ∧ ds.length + r.length = t.length := by
  unfold Parser.digits at h
  split at h
  · split at h
    · next ch rest _ =>
      have := sepTail_le (p := p) rest
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      simp only [List.length_cons]; omega
    · cases h
  · cases h

theorem lexInt_le {t ds r : Text} (h : Parser.lexInt t = some (ds, r)) : 1 ≤ ds.length ∧ ds.length + r.length = t.length := by
  unfold Parser.lexInt at h
  split at h
  · cases h; simp; omega
  · split at h
    · exact digits_le h
    · cases h
  · cases h

/-- A number that is read has a character at least. -/
theorem setRest_at {n : Nat} {r : Text} (h : r.length + 1 ≤ s.rest.length) : At 0 (modify fun s => { s with rest := r, off := s.off + n } : P Unit) (fun _ => 8) s :=
  ⟨by show 8 * r.length + s.kept + 8 ≤ 8 * s.rest.length + s.kept + 0; omega, trivial⟩

theorem nat_at : At 0 nat (fun _ => 8) s := by
  unfold nat
  refine At.get ?_
  split
  · next ds r h =>
    have := lexInt_le h
    have key : At 0 (do modify fun s => { s with rest := r, off := s.off + ds.length }; return digitsValue 10 (ds.filter (· != '_')) : P Nat) (fun _ => 8) s :=
      At.bind (setRest_at (by omega)) (Nat.le_refl _) fun _ _ _ => .pure (Nat.le_refl _)
    split
    · trivial
    · dsimp only
      split
      · trivial
      · exact key
  · trivial

theorem decnum_at {neg : Bool} : At 0 (decnum neg) (fun _ => 8) s := by
  unfold decnum
  refine At.get ?_
  split
  · next ds r h =>
    have := lexInt_le h
    dsimp only
    repeat' split
    all_goals first
      | exact At.expected
      | exact At.fail
      | (refine At.bind (setRest_at ?_) (Nat.le_refl _) fun _ _ _ => .pure (Nat.le_refl _)
         first
          | (dsimp only; omega)
          | (have := digits_le (by assumption); simp only [List.length_cons] at *; omega))
  · trivial

/-! ## Expressions -/

/-- A node more; its index is worth three to the node that it becomes a part of. -/
theorem pushE_at {n : ENode} : At (n.weight + 3) (pushE n) (fun _ => 3) s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (sumOf ENode.weight (s.es.push n) + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 3 ≤
    8 * s.rest.length + (sumOf ENode.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + (n.weight + 3)
  rw [sumOf_push]; omega

theorem deeper_at {d o : Nat} : At 0 (deeper d o) (fun _ => 0) s := by
  unfold deeper
  split
  · trivial
  · exact .pure (Nat.le_refl _)

/-- Of a condition of an `if`: what the first of the rest is. -/
theorem lit_at : At 0 lit (fun l => l.weight + 1) s := by
  unfold lit
  refine At.bind ws_at (Nat.le_refl _) fun _ t _ => At.get ?_
  split
  · next r h => exact At.bind (basicString_at h) (Nat.le_refl _) fun x _ _ => .pure (by simp only [ELit.weight]; omega)
  · split
    · exact At.bind adv_any (Nat.le_refl _) fun _ _ _ => At.bind decnum_at (Nat.le_refl _) fun _ _ _ => .pure (by simp only [ELit.weight]; omega)
    · trivial
  · split
    · exact At.bind decnum_at (Nat.le_refl _) fun _ _ _ => .pure (by simp only [ELit.weight]; omega)
    · trivial
  · trivial

theorem adv_cons {k : Nat} {ch : Char} {r : Text} (hr : s.rest = ch :: r) (hk : 1 ≤ k) : At 0 (adv k) (fun _ => 8) s := adv_some hk (by rw [hr]; simp)
theorem adv_if {k m : Nat} {b : Bool} (h : b = true → m ≤ s.rest.length) (hb : b = true) (hk : 1 ≤ k) (hm : 1 ≤ m) : At 0 (adv k) (fun _ => 8) s :=
  adv_some hk (Nat.le_trans hm (h hb))

/-! What fails has nothing after it, and a check of the depth changes nothing. -/

theorem At.fail_bind {k : Code} {r : String} {f : α → P β} : At c (Parse.fail k r >>= f) u s := Gives.bind Gives.fail
theorem At.failAt_bind {k : Code} {r : String} {o : Nat} {f : α → P β} : At c (Parse.failAt k r o >>= f) u s := Gives.bind Gives.failAt
theorem At.expected_bind {m : String} {k : Code} {f : α → P β} : At c (Parse.expected m k >>= f) u s := Gives.bind Gives.expected
theorem At.deeper_bind {d o : Nat} {f : Unit → P β} (h : At c (f ()) u s) : At c (deeper d o >>= f) u s := by
  unfold deeper
  split
  · exact Gives.bind Gives.failAt
  · exact h
theorem At.typeDeeper_bind {d o : Nat} {f : Unit → P β} (h : At c (f ()) u s) : At c (typeDeeper d o >>= f) u s := by
  unfold typeDeeper
  split
  · exact Gives.bind Gives.failAt
  · exact h

/-- Past a `..`, what is left is what was looked at. -/
theorem At.dots_bind {a b : Char} {r : Text} {f : Unit → P β} (hr : s.rest = a :: b :: r) (h : ∀ t : St, t.rest = r → At c (f ()) u t) : At c (adv 2 >>= f) u s := by
  have h0 : Gives (adv 2) s fun _ t => t.rest = r ∧ t.credit ≤ s.credit :=
    ⟨by show s.rest.drop 2 = r; rw [hr]; rfl, by show 8 * (s.rest.drop 2).length + s.kept ≤ 8 * s.rest.length + s.kept; rw [List.length_drop]; omega⟩
  exact Gives.bind (h0.mono fun _ t ht => (h t ht.1).mono fun _ _ h' => ⟨by have := h'.1; have := ht.2; omega, trivial⟩)

theorem basicString_head {r : Text} (hr : s.rest = r) (h : (r.head? == some '"') = true) : At 0 basicString (fun x => 8 * (x.length + 2)) s := by
  cases r with
  | nil => simp at h
  | cons ch r => simp at h; subst h; exact basicString_at hr

theorem At.assoc_bind {γ : Type} {x : P γ} {g : γ → P α} {f : α → P β} (h : At c (x >>= fun a => g a >>= f) u s) : At c ((x >>= g) >>= f) u s := by
  have e : (x >>= g) >>= f = x >>= fun a => g a >>= f := by
    funext s
    simp only [Bind.bind, EStateM.bind]
    cases x s <;> rfl
  rw [e]; exact h
theorem At.pure_bind {a : α} {f : α → P β} (h : At c (f a) u s) : At c (Pure.pure a >>= f) u s := h

theorem adv_unless {k m : Nat} {b : Bool} (h : b = true → m ≤ s.rest.length) (hb : ¬(!b) = true) (hk : 1 ≤ k) (hm : 1 ≤ m) : At 0 (adv k) (fun _ => 8) s :=
  adv_if h (by simpa using hb) hk hm

theorem record_weight {b : Bool} {ms : Array Mem} : (TNode.record b ms).weight = 1 + sumOf (fun m => 1 + m.kids.length) ms := rfl
theorem variant_weight {b : Bool} {as : Array Alt} {o : Nat} : (TNode.variant b as o).weight = 1 + sumOf (fun a => 1 + a.kids.length) as := rfl
theorem app_weight {x : String} {o : Nat} {as : Array Nat} : (TNode.app x o as).weight = 1 + as.size := rfl
theorem param_weight {x : String} {o : Nat} : (TNode.param x o).weight = 1 := rfl

/-- What is left when a part has been gone through. -/
macro "weigh" : tactic => `(tactic| first
  | omega
  | (try intro a
     simp only [sumOf_push, sumOf_empty, sumOf_one, Array.size_push, List.size_toArray, List.length_cons, List.length_nil, Array.size_empty, Array.length_toList,
      ENode.weight, ELit.weight, PNode.weight, record_weight, variant_weight, app_weight, param_weight, Mem.kids, Alt.kids,
      Cond.weight, CondBody.weight, textWeight, Binder.weight, subsWeight, Sub.weight, Clause.weight, Example.weight, Rule.weight, ruleWeight, CItem.weight, Def.weight] at *
     omega))

/-- Goes through a part of the parser, with these facts for the parts it calls; what is left is arithmetic. -/
syntax "pay" "[" term,* "]" : tactic
macro_rules
  | `(tactic| pay [$ts,*]) => `(tactic| repeat' with_reducible first
      | exact At.fail | exact At.failAt | exact At.expected
      | exact At.fail_bind | exact At.failAt_bind | exact At.expected_bind
      | refine At.deeper_bind ?_ | refine At.typeDeeper_bind ?_
      | (refine At.pure ?_; weigh)
      | refine At.get ?_
      | refine At.dots_bind (by assumption) fun _ _ => ?_
      | refine At.pure_bind ?_
      | refine At.assoc_bind ?_
      | (refine At.bind (by first
            | exact basicString_head (by assumption) (by assumption)
            | exact ws_at | exact isNext_at | exact punct_at | exact isWord_at | exact keyword_at | exact isDots_at | exact isSpread_at | exact name_at | exact upperName_at
            | exact basicString_at (by assumption) | exact str_at | exact nat_at | exact decnum_at | exact lit_at | exact deeper_at
            | exact adv_word (by assumption) (isUpper_start (by assumption))
            | exact adv_word (by assumption) (lower_start (by assumption))
            | exact adv_cons (by assumption) (by decide)
            | exact adv_if (by assumption) (by assumption) (by decide) (by decide)
            | exact adv_unless (by assumption) (by assumption) (by decide) (by decide)
            | exact pushE_at
            $[| exact $ts]*
            | exact adv_any) (by weigh) fun _ _ h => ?_)
      | (refine At.last (by first | exact pushE_at $[| exact $ts]*) ?_ ?_ <;> weigh)
      | split
      | dsimp only)

theorem lits_at : ∀ (n : Nat) (acc : Array ELit) (s : St), At (sumOf ELit.weight acc) (lits n acc) (fun ls => sumOf ELit.weight ls) s
  | 0, _, _ => trivial
  | n + 1, acc, s => by
    unfold lits
    pay [lits_at n _ _]

theorem adv_len {ch : Char} {r : Text} (hr : s.rest = ch :: r) (h : (wordAt s.rest == "len" || wordAt s.rest == "has") = true) : At 0 (adv (wordAt s.rest).length) (fun _ => 8) s := by
  refine adv_cons hr ?_
  simp only [Bool.or_eq_true, beq_iff_eq] at h
  rcases h with h | h <;> rw [h] <;> decide

/-- What the parts of an expression leave, with fuel `n`: three for the index of each node. -/
structure ExprsAt (n : Nat) : Prop where
  expr : ∀ d s, At 0 (expr n d) (fun _ => 3) s
  disjRest : ∀ d a s, At 3 (disjRest n d a) (fun _ => 3) s
  conjRest : ∀ d a s, At 3 (conjRest n d a) (fun _ => 3) s
  neg : ∀ d s, At 0 (neg n d) (fun _ => 3) s
  cmp : ∀ d s, At 0 (cmp n d) (fun _ => 3) s
  sum : ∀ d s, At 0 (sum n d) (fun _ => 3) s
  sumRest : ∀ d a s, At 3 (sumRest n d a) (fun _ => 3) s
  termRest : ∀ d a s, At 3 (termRest n d a) (fun _ => 3) s
  unary : ∀ d s, At 0 (unary n d) (fun _ => 3) s
  args : ∀ d s, At 0 (args n d) (fun as => 3 * as.size) s
  argsRest : ∀ d acc s, At (3 * acc.size) (argsRest n d acc) (fun as => 3 * as.size) s

theorem exprs_at : ∀ n, ExprsAt n
  | 0 => by
    constructor <;> intros
    · unfold expr; trivial
    · unfold disjRest; trivial
    · unfold conjRest; trivial
    · unfold neg; trivial
    · unfold cmp; trivial
    · unfold sum; trivial
    · unfold sumRest; trivial
    · unfold termRest; trivial
    · unfold unary; trivial
    · unfold args; trivial
    · unfold argsRest; trivial
  | n + 1 => by
    have h := exprs_at n
    constructor
    · intro d s
      unfold expr
      pay [h.expr _ _, h.disjRest _ _ _, h.conjRest _ _ _, h.neg _ _]
    · intro d a s
      unfold disjRest
      pay [h.disjRest _ _ _, h.conjRest _ _ _, h.neg _ _]
    · intro d a s
      unfold conjRest
      pay [h.conjRest _ _ _, h.neg _ _]
    · intro d s
      unfold neg
      pay [h.neg _ _, h.cmp _ _]
    · intro d s
      unfold cmp
      pay [h.sum _ _, lits_at _ _ _]
    · intro d s
      unfold sum
      pay [h.sumRest _ _ _, h.termRest _ _ _, h.unary _ _]
    · intro d a s
      unfold sumRest
      pay [h.sumRest _ _ _, h.termRest _ _ _, h.unary _ _]
    · intro d a s
      unfold termRest
      pay [h.termRest _ _ _, h.unary _ _]
    · intro d s
      unfold unary
      pay [adv_len (by assumption) (by assumption), h.unary _ _, h.expr _ _, h.args _ _]
    · intro d s
      unfold args
      pay [h.expr _ _, h.argsRest _ _ _]
    · intro d acc s
      unfold argsRest
      pay [h.expr _ _, h.argsRest _ _ _]

/-- An expression that is read is worth its weight, and three more. -/
theorem exprOf_at {p : P Nat} (hp : ∀ s, At 0 p (fun _ => 3) s) : At 0 (exprOf p) (fun e => Exp.weight e + 3) s := by
  unfold exprOf
  have h1 : At 0 (modify fun s => { s with es := #[] } : P Unit) (fun _ => 0) s := ⟨by
    show 8 * s.rest.length + (0 + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 0 ≤ 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 0
    omega, trivial⟩
  refine At.bind h1 (Nat.le_refl _) fun _ t _ => At.bind (hp t) (Nat.le_refl _) fun _ u _ => ⟨?_, trivial⟩
  show 8 * u.rest.length + (0 + Pat.weight u.ps + weightOf u.ts + u.unknownAttrs.size) + (Exp.weight u.es + 3) ≤ 8 * u.rest.length + (Exp.weight u.es + Pat.weight u.ps + weightOf u.ts + u.unknownAttrs.size) + _
  omega

/-! ## Patterns -/

theorem pushP_at {n : PNode} : At (n.weight + 3) (pushP n) (fun _ => 3) s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (Exp.weight s.es + sumOf PNode.weight (s.ps.push n) + weightOf s.ts + s.unknownAttrs.size) + 3 ≤
    8 * s.rest.length + (Exp.weight s.es + sumOf PNode.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + (n.weight + 3)
  rw [sumOf_push]; omega

theorem local_at {x : String} {o : Nat} : At 0 (local' x o) (fun _ => 0) s := ⟨Nat.le_refl _, trivial⟩

theorem startsPart_word {ch : Char} {r : Text} (hr : s.rest = ch :: r) (h : startsPart s.rest = true) (h1 : ch = '"' → False) (h2 : ch = '(' → False) (h3 : ch = '{' → False) :
    At 0 (adv (wordAt s.rest).length) (fun _ => 8) s := by
  refine adv_word hr ?_
  rw [hr] at h
  simp only [startsPart, Bool.or_eq_true, beq_iff_eq] at h
  split at h
  · next hc => rcases hc with (hc | hc) | hc <;> first | exact (h1 hc).elim | exact (h2 hc).elim | exact (h3 hc).elim
  · next hc =>
    by_cases hl : isLowerStart ch = true
    · exact lower_start hl
    · rw [ite_eq_right hl] at h; cases h

theorem startsPart_name (h : startsPart s.rest = true) (h1 : ∀ r : Text, s.rest = '"' :: r → False) (h2 : ∀ r : Text, s.rest = '(' :: r → False) (h3 : ∀ r : Text, s.rest = '{' :: r → False) :
    At 0 (adv (wordAt s.rest).length) (fun _ => 8) s := by
  cases hr : s.rest with
  | nil => rw [hr] at h; cases h
  | cons ch r => rw [← hr]; exact startsPart_word hr h (fun e => h1 r (e ▸ hr)) (fun e => h2 r (e ▸ hr)) fun e => h3 r (e ▸ hr)

/-- The worth of a list of parts: three for each, and more than there is if it were empty, which it never is. -/
def partsWorth (ps : Array Nat) : Nat := if ps.size = 0 then 100 else 3 * ps.size

theorem partsWorth_one {p : Nat} : partsWorth #[p] = 3 := rfl
theorem partsWorth_push {ps : Array Nat} {p : Nat} : partsWorth (ps.push p) ≤ partsWorth ps + 3 := by
  simp only [partsWorth, Array.size_push]; split <;> split <;> omega

structure PatsAt (n : Nat) : Prop where
  pattern : ∀ d s, At 0 (pattern n d) (fun _ => 3) s
  alts : ∀ d acc s, At (partsWorth acc) (alts n d acc) partsWorth s
  pseq : ∀ d s, At 0 (pseq n d) (fun _ => 3) s
  parts : ∀ d acc s, At (partsWorth acc) (parts n d acc) partsWorth s
  prep : ∀ d s, At 0 (prep n d) (fun _ => 3) s
  prim : ∀ d s, At 0 (prim n d) (fun _ => 3) s

/-- One part, or a node for more. -/
theorem group_at {ps : Array Nat} {f : Array Nat → PNode} (hf : ∀ ps, (f ps).weight = 1 + ps.size) {k : Nat} (hk : partsWorth ps ≤ k) :
    At k (if ps.size == 1 then return ps[0]! else pushP (f ps) : P Nat) (fun _ => 3) s := by
  unfold partsWorth at hk
  split
  · next h => refine .pure ?_; simp only [beq_iff_eq] at h; split at hk <;> omega
  · next h => refine At.last pushP_at ?_ fun _ => Nat.le_add_right _ _; rw [hf]; simp only [beq_iff_eq] at h; split at hk <;> omega

theorem pats_at : ∀ n, PatsAt n
  | 0 => by
    constructor <;> intros
    · unfold pattern; trivial
    · unfold alts; trivial
    · unfold pseq; trivial
    · unfold parts; trivial
    · unfold prep; trivial
    · unfold prim; trivial
  | n + 1 => by
    have h := pats_at n
    have he := exprs_at n
    constructor
    · intro d s
      unfold pattern
      exact At.bind (h.pseq _ _) (Nat.le_refl _) fun p t _ => At.bind (h.alts d #[p] t) (Nat.le_refl _) fun ps u _ => group_at (f := .alt) (fun _ => rfl) (by omega)
    · intro d acc s
      unfold alts
      refine At.bind isNext_at (Nat.zero_le _) fun b t _ => ?_
      split
      · exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind (h.pseq _ _) (Nat.zero_le _) fun p _ _ => At.last (h.alts _ _ _) (by have := partsWorth_push (ps := acc) (p := p); omega) fun _ => Nat.le_add_right _ _
      · exact .pure (by omega)
    · intro d s
      unfold pseq
      exact At.bind (h.prep _ _) (Nat.le_refl _) fun p t _ => At.bind (h.parts d #[p] t) (Nat.le_refl _) fun ps u _ => group_at (f := .seq) (fun _ => rfl) (by omega)
    · intro d acc s
      unfold parts
      refine At.get (At.bind ws_at (Nat.zero_le _) fun _ t _ => At.get ?_)
      split
      · dsimp only
        split
        · exact .expected_bind
        exact At.bind (h.prep _ _) (Nat.zero_le _) fun p _ _ => At.last (h.parts _ _ _) (by have := partsWorth_push (ps := acc) (p := p); omega) fun _ => Nat.le_add_right _ _
      · exact .pure (by omega)
    · intro d s
      unfold prep
      pay [h.prim _ _, pushP_at]
    · intro d s
      unfold prim
      pay [h.pattern _ _, pushP_at, local_at, exprOf_at fun s => he.sum _ s, startsPart_name (by assumption) (by assumption) (by assumption) (by assumption)]

theorem patOf_at {n : Nat} : At 0 (patOf n) (fun p => Pat.weight p + 3) s := by
  unfold patOf
  have h1 : At 0 (modify fun s => { s with ps := #[] } : P Unit) (fun _ => 0) s := ⟨by
    show 8 * s.rest.length + (Exp.weight s.es + 0 + weightOf s.ts + s.unknownAttrs.size) + 0 ≤ 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 0
    omega, trivial⟩
  refine At.bind h1 (Nat.le_refl _) fun _ t _ => At.bind ((pats_at n).pattern 0 t) (Nat.le_refl _) fun _ u _ => ⟨?_, trivial⟩
  show 8 * u.rest.length + (Exp.weight u.es + 0 + weightOf u.ts + u.unknownAttrs.size) + (Pat.weight u.ps + 3) ≤ 8 * u.rest.length + (Exp.weight u.es + Pat.weight u.ps + weightOf u.ts + u.unknownAttrs.size) + _
  omega

/-! ## The values of examples -/

section
open Haus.Grammar

theorem blockLines_length {indent t : Text} {ss : List Text} (h : BlockLines indent t ss) : (List.intercalate ['\n'] ss).length ≤ t.length := by
  induction h with
  | nil => exact Nat.le_refl _
  | line raw nl rest x ss hl hn _ ih =>
    have h1 : x.length ≤ raw.length := by
      cases hl with
      | indented r x hc => have := chars_length hc; rw [List.length_append]; omega
      | blank => exact Nat.zero_le _
    have h2 : 1 ≤ nl.length := by rcases hn with rfl | rfl <;> decide
    have h3 : (List.intercalate ['\n'] (x :: ss)).length ≤ x.length + 1 + (List.intercalate ['\n'] ss).length := by
      cases ss with
      | nil => simp [List.intercalate]
      | cons y ss => simp [List.intercalate, List.intersperse]; omega
    simp only [List.length_append]; omega

theorem byteChars_length {t : Text} {bs : List UInt8} (h : ByteChars t bs) : 2 * bs.length ≤ t.length := by
  induction h with
  | nil => exact Nat.le_refl _
  | blank => simp only [List.length_cons]; omega
  | byte => simp only [List.length_cons]; omega

theorem key_length {L : Limits} {t : Text} {x : String} (h : Grammar.Key L t x) : x.length ≤ t.length := by
  cases h with
  | ident => simp
  | quoted _ h => have := basicString_length h; omega

/-- What decoding meets of a value, all together. -/
def met (v : Value) : Nat := (measure v).1 + (measure v).2
def metList (xs : List Value) : Nat := (measureList xs).1 + (measureList xs).2
def metFields (fs : List (String × Value)) : Nat := (measureFields fs).1 + (measureFields fs).2

theorem numberLit_pos {L : Limits} {t : Text} (h : NumberLit L t) : 1 ≤ t.length := by
  cases h with
  | decimal s i f e _ hi =>
    have : 1 ≤ i.length := by cases hi <;> simp
    simp only [List.length_append]; omega
  | hex => simp only [List.length_append, List.length_cons]; omega
  | binary => simp only [List.length_append, List.length_cons]; omega

theorem tag_pos {t : Text} (h : Tag t) : 1 ≤ t.length := by obtain ⟨c, cs, rfl, _⟩ := h; simp

mutual
/-- Decoding meets at most five for each character of the text that a value was read from, which has one at least. -/
theorem val_met {L : Limits} {n : Nat} {t : Text} {v : Value} : Val L n t v → 1 ≤ t.length ∧ met v ≤ 5 * t.length
  | .number _ t h => by
    have h1 := numberLit_pos h
    have h2 := Haus.Linear.normalizeNumber_length t
    simp only [met, measure] at *; omega
  | .string _ _ _ h => by have := basicString_length h; simp only [met, measure]; omega
  | .blockString _ _ _ h => by
    cases h with
    | mk sp nl content indent ss _ _ _ h _ _ =>
      have h1 := blockLines_length h
      have h2 : (blockText ss).length = (List.intercalate ['\n'] ss).length := by simp [blockText]
      simp only [met, measure, h2, List.length_append, List.length_cons]; omega
  | .bytes _ _ _ h _ => by have := byteChars_length h; simp only [met, measure, List.length_append, List.length_cons]; omega
  | .array _ _ _ hi => by have := items_met hi; simp only [met, metList, measure, List.length_append, List.length_cons] at *; omega
  | .record _ _ _ hr => by have := record_met hr; simp only [met, metFields, measure] at *; omega
  | .tag _ _ ht _ => by have := tag_pos ht; simp only [met, measure, measureList, String.length_ofList]; omega
  | .payload _ _ _ _ _ ht _ _ hi _ => by
    have := tag_pos ht; have := items_met hi
    simp only [met, metList, measure, String.length_ofList, List.length_append, List.length_cons] at *; omega
  | .recordPayload _ _ _ _ _ ht _ _ hr => by
    have := tag_pos ht; have := record_met hr
    simp only [met, metFields, measure, measureList, String.length_ofList, List.length_append] at *; omega

theorem items_met {L : Limits} {n : Nat} {t : Text} {xs : List Value} : Items L n t xs → metList xs ≤ 5 * t.length
  | .empty .. => by simp [metList, measureList]
  | .some _ _ _ _ _ hi => by have := itemsFrom_met hi; simp only [List.length_append]; omega

theorem itemsFrom_met {L : Limits} {n : Nat} {t : Text} {xs : List Value} : ItemsFrom L n t xs → metList xs ≤ 5 * t.length
  | .last _ _ _ _ hv _ => by have := val_met hv; simp only [met, metList, measureList, List.length_append] at *; omega
  | .lastComma _ _ _ _ _ hv _ _ => by have := val_met hv; simp only [met, metList, measureList, List.length_append] at *; omega
  | .cons _ _ _ _ _ _ _ hv _ _ hi => by have := val_met hv; have := itemsFrom_met hi; simp only [met, metList, measureList, List.length_append] at *; omega

theorem record_met {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Record L n t fs → 2 ≤ t.length ∧ metFields fs + 10 ≤ 5 * t.length
  | .mk _ _ _ hf _ => by have := fields_met hf; simp only [List.length_append, List.length_cons, List.length_nil]; omega

theorem fields_met {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Grammar.Fields L n t fs → metFields fs ≤ 5 * t.length
  | .empty .. => by simp [metFields, measureFields]
  | .some _ _ _ _ _ hi => by have := fieldsFrom_met hi; simp only [List.length_append]; omega

theorem fieldsFrom_met {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : FieldsFrom L n t fs → metFields fs ≤ 5 * t.length
  | .last _ _ _ _ hv _ => by have := field_met hv; simp only [met, metFields, measureFields, List.length_append] at *; omega
  | .lastComma _ _ _ _ _ hv _ _ => by have := field_met hv; simp only [met, metFields, measureFields, List.length_append] at *; omega
  | .cons _ _ _ _ _ _ _ hv _ _ hi => by have := field_met hv; have := fieldsFrom_met hi; simp only [met, metFields, measureFields, List.length_append] at *; omega

theorem field_met {L : Limits} {n : Nat} {t : Text} {x : String × Value} : Field L n t x → met x.2 + x.1.length ≤ 5 * t.length
  | .mk _ _ _ _ _ _ _ hk _ _ hv => by have := val_met hv; have := key_length hk; simp only [List.length_append, List.length_cons]; omega
end

end

/-- An example's value is worth its weight as an example. -/
theorem value_at {fuel : Nat} : At 0 (value fuel) (fun v => 2 + (measure v).1 + (measure v).2) s := by
  unfold value
  refine At.get ?_
  split
  · next x r h =>
    obtain ⟨t1, h1, h2⟩ := Haus.Sound.value_sound _ _ _ _ _ _ h
    have h3 := val_met h2
    have h4 := congrArg List.length h1
    rw [List.length_append] at h4
    refine ⟨?_, trivial⟩
    show 8 * r.length + s.kept + (2 + (measure x).1 + (measure x).2) ≤ 8 * s.rest.length + s.kept + 0
    simp only [met] at h3; omega
  · trivial

/-! ## Attributes -/

theorem attrArgs_at (fuel start : Nat) : ∀ (n : Nat) (acc : Array Value) (s : St), At 0 (attrArgs fuel start n acc) (fun _ => 0) s
  | 0, _, _ => trivial
  | n + 1, acc, s => by
    unfold attrArgs
    pay [value_at, attrArgs_at fuel start n _ _]

theorem attr_at {a : Attr} : At 1 (modify fun s => { s with unknownAttrs := s.unknownAttrs.push a } : P Unit) (fun _ => 0) s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + (s.unknownAttrs.push a).size) + 0 ≤ 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 1
  rw [Array.size_push]; omega

theorem attributes_at (fuel : Nat) : ∀ (n : Nat) (dep : Bool) (first : Option Nat) (s : St), At 0 (attributes fuel n dep first) (fun _ => 0) s
  | 0, _, _, _ => trivial
  | n + 1, dep, first, s => by
    unfold attributes
    pay [attrArgs_at _ _ _ _ _, attr_at, attributes_at fuel n _ _ _]

/-! ## Types -/

theorem pushT_at {n : TNode} : At (n.weight + 3) (pushT n) (fun _ => 3) s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf (s.ts.push n) + s.unknownAttrs.size) + 3 ≤
    8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + (n.weight + 3)
  rw [weightOf_push]; omega

theorem adv_upper (h : s.rest.head?.any isUpper = true) : At 0 (adv (wordAt s.rest).length) (fun _ => 8) s := by
  cases hr : s.rest with
  | nil => rw [hr] at h; simp at h
  | cons ch r => rw [← hr]; exact adv_word hr (isUpper_start (by simpa [hr] using h))

theorem lower_and {ch : Char} {q : Bool} (h : (isLowerStart ch && q) = true) : isStart ch = true := lower_start (by simp only [Bool.and_eq_true] at h; exact h.1)

theorem spreadName_at : At 0 spreadName (fun _ => 0) s := by
  unfold spreadName
  pay []

theorem fieldKey_at {m : String} : At 0 (fieldKey m) (fun _ => 0) s := by
  unfold fieldKey
  pay [basicString_at (by assumption)]

structure TypesAt (n : Nat) : Prop where
  type : ∀ d s, At 0 (type n d) (fun _ => 3) s
  atoms : ∀ d acc s, At (3 * acc.size) (atoms n d acc) (fun as => 3 * as.size) s
  atom : ∀ d s, At 0 (atom n d) (fun _ => 3) s
  record : ∀ d c s, At 8 (record n d c) (fun _ => 3) s
  members : ∀ d ms s, At (sumOf (fun m => 1 + m.kids.length) ms) (members n d ms) (sumOf fun m => 1 + m.kids.length) s
  variant : ∀ d c o s, At 8 (variant n d c o) (fun _ => 3) s
  cases : ∀ d as s, At (sumOf (fun a => 1 + a.kids.length) as) (cases n d as) (sumOf fun a => 1 + a.kids.length) s

theorem types_at : ∀ n, TypesAt n
  | 0 => by
    constructor <;> intros
    · unfold type; trivial
    · unfold atoms; trivial
    · unfold atom; trivial
    · unfold record; trivial
    · unfold members; trivial
    · unfold variant; trivial
    · unfold cases; trivial
  | n + 1 => by
    have h := types_at n
    constructor
    · intro d s
      unfold type
      pay [adv_upper (by assumption), h.atoms _ _ _, h.atom _ _, pushT_at]
    · intro d acc s
      unfold atoms
      pay [h.atoms _ _ _, h.atom _ _]
    · intro d s
      unfold atom
      pay [adv_word (by assumption) (lower_and (by assumption)), h.type _ _, h.record _ _ _, h.variant _ _ _ _, pushT_at]
    · intro d c s
      unfold record
      pay [h.members _ _ _, pushT_at]
    · intro d ms s
      unfold members
      pay [attributes_at _ _ _ _ _, spreadName_at, fieldKey_at, h.type _ _, h.members _ _ _]
    · intro d c o s
      unfold variant
      pay [h.cases _ _ _, pushT_at]
    · intro d as s
      unfold cases
      pay [attributes_at _ _ _ _ _, spreadName_at, h.atoms _ _ _, h.cases _ _ _]

/-! ## Rules -/

theorem expr_at {n d : Nat} : At 0 (expr n d) (fun _ => 3) s := (exprs_at n).expr d s

theorem cond_at {n : Nat} : At 0 (cond n) (fun x => x.weight + 1) s := by
  unfold cond
  pay [patOf_at, exprOf_at fun s => expr_at]

theorem conds_at (n : Nat) (stop : String → Bool) : ∀ (k : Nat) (acc : Array Cond) (s : St), At (sumOf Cond.weight acc) (conds n stop k acc) (sumOf Cond.weight) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold conds
    pay [cond_at, conds_at n stop k _ _]

theorem subsWeight_append : ∀ xs ys : List Sub, subsWeight (xs ++ ys) = subsWeight xs + subsWeight ys
  | [], ys => by simp [subsWeight]
  | x :: xs, ys => by simp only [List.cons_append, subsWeight, subsWeight_append xs ys]; omega
theorem subsWeight_reverse : ∀ xs : List Sub, subsWeight xs.reverse = subsWeight xs
  | [] => rfl
  | x :: xs => by rw [List.reverse_cons, subsWeight_append, subsWeight_reverse xs]; simp only [subsWeight]; omega

theorem binders_at : ∀ n, (∀ d s, At 0 (binder n d) (fun b => b.weight + 1) s) ∧ ∀ d acc s, At (subsWeight acc) (subs n d acc) subsWeight s
  | 0 => ⟨fun _ _ => by unfold binder; trivial, fun _ _ _ => by unfold subs; trivial⟩
  | n + 1 => by
    obtain ⟨h1, h2⟩ := binders_at n
    constructor
    · intro d s
      unfold binder
      pay [h2 _ _ _]
    · intro d acc s
      unfold subs
      pay [h1 _ _, h2 _ _ _, local_at]
      all_goals (refine At.pure ?_; rw [subsWeight_reverse]; weigh)

theorem clause_at {n o : Nat} : At 0 (clause n o) (fun x => x.weight) s := by
  unfold clause
  pay [patOf_at, (binders_at n).1 _ _, conds_at _ _ _ _ _]

theorem exampleValue_at {fuel : Nat} : At 0 (exampleValue fuel) (fun v => 2 + (measure v).1 + (measure v).2) s := by
  have h := value_at (s := s) (fuel := fuel)
  unfold At Gives exampleValue at *
  cases hv : value fuel s with
  | ok v t => rw [hv] at h; exact h
  | error e t => trivial

theorem examples_at (n : Nat) : ∀ (k : Nat) (ok : Option Bool) (acc : Array Example) (s : St), At (sumOf Example.weight acc) (examples n k ok acc) (sumOf Example.weight) s
  | 0, _, _, _ => by unfold examples; trivial
  | k + 1, some ok, acc, s => by
    unfold examples
    pay [exampleValue_at, examples_at n k _ _ _]
  | k + 1, none, acc, s => by
    unfold examples
    pay [examples_at n k _ _ _]

theorem clauses_at (n : Nat) : ∀ (k : Nat) (acc : Array Clause) (s : St), At (sumOf Clause.weight acc) (clauses n k acc) (sumOf Clause.weight) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold clauses
    pay [clause_at, clauses_at n k _ _]

theorem rule_at {n o : Nat} : At 0 (rule n o) Rule.weight s := by
  unfold rule
  pay [clauses_at _ _ _ _, examples_at _ _ _ _ _]

/-! ## Definitions and files -/

theorem params_at : ∀ (k : Nat) (acc : Array String) (s : St), At acc.size (params k acc) (fun ps => ps.size) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold params
    pay [params_at k _ _]

theorem fnParams_at : ∀ (k : Nat) (acc : Array String) (s : St), At acc.size (fnParams k acc) (fun ps => ps.size) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold fnParams
    pay [local_at, fnParams_at k _ _]

theorem citem_at : At 0 citem (fun x => x.weight + 1) s := by
  unfold citem
  pay [adv_word (by assumption) (lower_and (by assumption))]

theorem citems_at : ∀ (k : Nat) (acc : Array CItem) (s : St), At (sumOf CItem.weight acc) (citems k acc) (sumOf CItem.weight) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold citems
    pay [citem_at, citems_at k _ _]

theorem fnDef_at {n o : Nat} : At 0 (fnDef n o) Def.weight s := by
  unfold fnDef
  pay [fnParams_at _ _ _, exprOf_at fun s => expr_at]

theorem patDef_at {n o : Nat} : At 0 (patDef n o) Def.weight s := by
  unfold patDef
  pay [patOf_at, conds_at _ _ _ _ _]

theorem charsDef_at {n o : Nat} : At 0 (charsDef n o) Def.weight s := by
  unfold charsDef
  pay [citem_at, citems_at _ _ _]

theorem resetT_at : At 0 (modify fun s => { s with ts := #[] } : P Unit) (fun _ => 0) s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + 0 + s.unknownAttrs.size) + 0 ≤ 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 0
  omega

theorem takeT_at : At 0 (modifyGet fun s => (s.ts, { s with ts := #[] }) : P (Array TNode)) weightOf s := by
  refine ⟨?_, trivial⟩
  show 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + 0 + s.unknownAttrs.size) + weightOf s.ts ≤ 8 * s.rest.length + (Exp.weight s.es + Pat.weight s.ps + weightOf s.ts + s.unknownAttrs.size) + 0
  omega

theorem typeDef_at {n o : Nat} {dep : Bool} : At 0 (typeDef n o dep) Def.weight s := by
  unfold typeDef
  pay [params_at _ _ _, resetT_at, takeT_at, (types_at n).type _ _, rule_at]

theorem importNames_at : ∀ (k : Nat) (acc : Array (String × Nat)) (s : St), At acc.size (importNames k acc) (fun ns => ns.size) s
  | 0, _, _ => trivial
  | k + 1, acc, s => by
    unfold importNames
    pay [importNames_at k _ _]

theorem module_at : At 0 module (fun _ => 0) s := by
  unfold module
  pay []

/-- What the definitions and imports of a file weigh. -/
def itemsWeight (f : File) : Nat := sumOf Def.weight f.defs + sumOf (fun i : Import => 1 + i.names.size) f.imports

theorem importDef_at {n o : Nat} : At 0 (importDef n o) (fun i => 1 + i.names.size) s := by
  unfold importDef
  pay [module_at, importNames_at _ _ _]

theorem items_at (n : Nat) : ∀ (k : Nat) (f : File) (s : St), At (itemsWeight f) (items n k f) itemsWeight s
  | 0, _, _ => trivial
  | k + 1, f, s => by
    have push : ∀ d : Def, itemsWeight { f with defs := f.defs.push d } = itemsWeight f + d.weight := fun d => by simp only [itemsWeight, sumOf_push]; omega
    have pushI : ∀ i : Import, itemsWeight { f with imports := f.imports.push i } = itemsWeight f + (1 + i.names.size) := fun i => by simp only [itemsWeight, sumOf_push]; omega
    have next : ∀ {c : Nat} (g : File) (s : St), itemsWeight g ≤ c → At c (items n k g) itemsWeight s := fun g s h => At.last (items_at n k g s) h fun _ => Nat.le_add_right _ _
    unfold items
    refine At.bind ws_at (Nat.zero_le _) fun _ t _ => At.get ?_
    split
    · exact .pure (by omega)
    refine At.bind (attributes_at _ _ _ _ _) (Nat.zero_le _) fun _ t _ => At.bind ws_at (Nat.zero_le _) fun _ u _ => At.get ?_
    dsimp only
    split
    · exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind typeDef_at (Nat.zero_le _) fun d _ _ => next _ _ (by rw [push]; omega)
    split
    · trivial
    split
    · split
      · exact .fail_bind
      exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind importDef_at (Nat.zero_le _) fun i _ _ => next _ _ (by rw [pushI]; omega)
    split
    · exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind fnDef_at (Nat.zero_le _) fun d _ _ => next _ _ (by rw [push]; omega)
    split
    · exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind patDef_at (Nat.zero_le _) fun d _ _ => next _ _ (by rw [push]; omega)
    split
    · exact At.bind adv_any (Nat.zero_le _) fun _ _ _ => At.bind charsDef_at (Nat.zero_le _) fun d _ _ => next _ _ (by rw [push]; omega)
    · trivial

end Parse

theorem parseFrom_weighs {t : Text} {o : Nat} {f : File} (h : parseFrom t o = .ok f) : f.weight ≤ 8 * t.length + 1 := by
  have key := Parse.items_at (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o }
  unfold Parse.At Parse.Gives at key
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
      · injection h with h
        subst h
        have h0 : Parse.St.credit { rest := t, off := o } = 8 * t.length := rfl
        have h1 : Parse.itemsWeight {} = 0 := rfl
        have h2 := key.1
        rw [h0, h1] at h2
        simp only [Parse.St.credit, Parse.St.kept] at h2
        have h3 : File.weight { g with unknownAttrs := s.unknownAttrs } = 1 + Parse.itemsWeight g + s.unknownAttrs.size := by simp only [File.weight, Parse.itemsWeight]; omega
        rw [h3]; omega

/-- **What a file holds is at most eight for each character of its text, and one**: its definitions, types, rules, strings and examples together. -/
theorem parse_weighs {t : Text} {f : File} (h : parse t = .ok f) : f.weight ≤ 8 * t.length + 1 := by
  unfold parse at h
  split at h
  · have := parseFrom_weighs h; simp only [List.length_cons]; omega
  · exact parseFrom_weighs h

end Haus.Compiled
