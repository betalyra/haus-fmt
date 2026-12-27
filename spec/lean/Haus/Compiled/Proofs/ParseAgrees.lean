import Haus.Compiled.ParseCount

/-!
# The parser that counts returns what the parser returns

`parseC_eq`: `Haus.Compiled.parseC` gives the file or the error that
`Haus.Compiled.parse` gives, for every text. Part by part: `Erases m x` says
that `m`, without its steps, is `x`.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus

namespace Count
open Parse (St wordAt)

variable {α β : Type}

/-- Without its steps, `m` is `x`. -/
def Erases (m : C α) (x : Parse.P α) : Prop := ∀ s, (m s).1 = x s

theorem Erases.pure {a : α} : Erases (Pure.pure a) (Pure.pure a) := fun _ => rfl
theorem Erases.lift {x : Parse.P α} {c : St → Nat} : Erases (lift x c) x := fun _ => rfl
theorem Erases.get : Erases MonadState.get MonadState.get := fun _ => rfl
theorem Erases.set {s : St} : Erases (set s) (set s) := fun _ => rfl
theorem Erases.modify {f : St → St} : Erases (modify f) (modify f) := fun _ => rfl
theorem Erases.modifyGet {f : St → α × St} : Erases (modifyGet f) (modifyGet f) := fun _ => rfl

theorem Erases.bind {m : C α} {x : Parse.P α} {f : α → C β} {g : α → Parse.P β} (h : Erases m x) (hf : ∀ a, Erases (f a) (g a)) : Erases (m >>= f) (x >>= g) := by
  intro s
  have h := h s
  simp only [Bind.bind, EStateM.bind]
  rw [← h]
  cases hm : m s with
  | mk r n => cases r with
    | ok a t => exact hf a t
    | error e t => rfl

theorem Erases.tick {n : Nat} {f : Unit → C β} {y : Parse.P β} (h : Erases (f ()) y) : Erases (tick n >>= f) y := h
theorem Erases.word {t : Text} {f : String → C β} {y : Parse.P β} (h : Erases (f (wordAt t)) y) : Erases (word t >>= f) y := h
theorem Erases.test {p : Text → Bool} {t : Text} {f : Bool → C β} {y : Parse.P β} (h : Erases (f (p t)) y) : Erases (test p t >>= f) y := h
theorem Erases.isTest {t : Text} {f : Bool → C β} {y : Parse.P β} (h : Erases (f (Parse.startsIs t)) y) : Erases (isTest t >>= f) y := h

theorem Erases.ite {c : Prop} [Decidable c] {m m' : C α} {x x' : Parse.P α} (h : c → Erases m x) (h' : ¬c → Erases m' x') : Erases (if c then m else m') (if c then x else x') := by
  split
  · exact h ‹_›
  · exact h' ‹_›

theorem ws_erases : Erases ws Parse.ws := .lift
theorem adv_erases {k : Nat} : Erases (adv k) (Parse.adv k) := .lift
theorem fail_erases {c : Code} {r : String} : Erases (fail c r : C α) (Parse.fail c r) := .lift
theorem failAt_erases {c : Code} {r : String} {o : Nat} : Erases (failAt c r o : C α) (Parse.failAt c r o) := .lift
theorem expected_erases {w : String} {c : Code} : Erases (expected w c : C α) (Parse.expected w c) := .lift
theorem basicString_erases : Erases basicString Parse.basicString := .lift
theorem value_erases {n : Nat} : Erases (value n) (Parse.value n) := .lift
theorem exampleValue_erases {n : Nat} : Erases (exampleValue n) (Parse.exampleValue n) := .lift
theorem nat_erases : Erases nat Parse.nat := .lift
theorem decnum_erases {b : Bool} : Erases (decnum b) (Parse.decnum b) := .lift

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| first
  | (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  | (rename_i h; exact (h rfl).elim) | (rename_i h; exact (h _ rfl).elim) | (rename_i h; exact (h _ _ rfl).elim)
  | (rename_i h _; exact (h rfl).elim) | (rename_i h _; exact (h _ rfl).elim) | (rename_i h _; exact (h _ _ rfl).elim)
  | skip)

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| first
  | contradiction
  | (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; simp at h; done)
  | (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  | (rename_i h; exact (h rfl).elim) | (rename_i h; exact (h _ rfl).elim) | (rename_i h; exact (h _ _ rfl).elim)
  | (rename_i h _; exact (h rfl).elim) | (rename_i h _; exact (h _ rfl).elim) | (rename_i h _; exact (h _ _ rfl).elim)
  | skip)

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| (
  try (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  try first | contradiction | (exfalso; simp_all; done)))

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| (
  try (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  try first | contradiction | (exfalso; simp_all; done)))

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| (
  try (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  try first | contradiction | (exfalso; simp_all; done)))

/-- After the same text was looked at on both sides: both found the same, or the case can't be. -/
macro "same" : tactic => `(tactic| (
  try (rename_i h; have hl : (_ :: _ : List Char) = _ := h; clear hl; cases h)
  try first | contradiction | (exfalso; simp_all; done)))

/-- Goes through both, part by part; `h, …` are for the parts that call each other. -/
syntax "erases" "[" term,* "]" : tactic
macro_rules
  | `(tactic| erases [$[$h],*]) => `(tactic| repeat' with_reducible first
    | exact Erases.pure | exact Erases.get | exact Erases.set | exact Erases.modify | exact Erases.modifyGet
    | exact ws_erases | exact adv_erases | exact fail_erases | exact failAt_erases | exact expected_erases
    | exact basicString_erases | exact value_erases | exact exampleValue_erases | exact nat_erases | exact decnum_erases
    $[| exact $h]*
    | refine Erases.tick ?_ | refine Erases.word ?_ | refine Erases.test ?_ | refine Erases.isTest ?_
    | refine Erases.bind Erases.get (St.rec fun _ _ _ _ _ _ _ => ?_)
    | refine Erases.bind ?_ (Prod.rec fun _ _ => ?_)
    | refine Erases.bind ?_ fun _ => ?_
    | refine Erases.ite (fun _ => ?_) fun _ => ?_
    | dsimp only
    | (split <;> same))

theorem isWord_erases (w : String) : Erases (isWord w) (Parse.isWord w) := by unfold isWord Parse.isWord; erases []
theorem isNext_erases (c : Char) : Erases (isNext c) (Parse.isNext c) := by unfold isNext Parse.isNext; erases []
theorem keyword_erases (w : String) : Erases (keyword w) (Parse.keyword w) := by unfold keyword Parse.keyword; erases [isWord_erases _]
theorem punct_erases (c : Char) : Erases (punct c) (Parse.punct c) := by unfold punct Parse.punct; erases [isNext_erases _]
theorem isDots_erases : Erases (isDots) (Parse.isDots) := by unfold isDots Parse.isDots; erases []
theorem name_erases (w : String) : Erases (name w) (Parse.name w) := by unfold name Parse.name; erases []
theorem upperName_erases (w : String) : Erases (upperName w) (Parse.upperName w) := by unfold upperName Parse.upperName; erases []
theorem str_erases : Erases (str) (Parse.str) := by unfold str Parse.str; erases []
theorem deeper_erases (d : Nat) (o : Nat) : Erases (deeper d o) (Parse.deeper d o) := by unfold deeper Parse.deeper; erases []
theorem pushE_erases (n : ENode) : Erases (pushE n) (Parse.pushE n) := by unfold pushE Parse.pushE; erases []
theorem lit_erases : Erases (lit) (Parse.lit) := by unfold lit Parse.lit; erases []

theorem lits_erases : ∀ (n : Nat) (acc : Array ELit), Erases (lits n acc) (Parse.lits n acc)
  | 0, _ => by unfold lits Parse.lits; exact fail_erases
  | n + 1, _ => by unfold lits Parse.lits; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, lit_erases, lits_erases n _]

/-- ExprsErase, with one fuel. -/
structure ExprsErase (n : Nat) : Prop where
  expr : ∀ (d : Nat), Erases (Count.expr n d) (Parse.expr n d)
  disjRest : ∀ (d : Nat) (a : Nat), Erases (Count.disjRest n d a) (Parse.disjRest n d a)
  conjRest : ∀ (d : Nat) (a : Nat), Erases (Count.conjRest n d a) (Parse.conjRest n d a)
  neg : ∀ (d : Nat), Erases (Count.neg n d) (Parse.neg n d)
  cmp : ∀ (d : Nat), Erases (Count.cmp n d) (Parse.cmp n d)
  sum : ∀ (d : Nat), Erases (Count.sum n d) (Parse.sum n d)
  sumRest : ∀ (d : Nat) (a : Nat), Erases (Count.sumRest n d a) (Parse.sumRest n d a)
  termRest : ∀ (d : Nat) (a : Nat), Erases (Count.termRest n d a) (Parse.termRest n d a)
  unary : ∀ (d : Nat), Erases (Count.unary n d) (Parse.unary n d)
  args : ∀ (d : Nat), Erases (Count.args n d) (Parse.args n d)
  argsRest : ∀ (d : Nat) (acc : Array Nat), Erases (Count.argsRest n d acc) (Parse.argsRest n d acc)

theorem exprsErase : ∀ n, ExprsErase n
  | 0 => by
    constructor <;> intros
    · unfold Count.expr Parse.expr; exact fail_erases
    · unfold Count.disjRest Parse.disjRest; exact fail_erases
    · unfold Count.conjRest Parse.conjRest; exact fail_erases
    · unfold Count.neg Parse.neg; exact fail_erases
    · unfold Count.cmp Parse.cmp; exact fail_erases
    · unfold Count.sum Parse.sum; exact fail_erases
    · unfold Count.sumRest Parse.sumRest; exact fail_erases
    · unfold Count.termRest Parse.termRest; exact fail_erases
    · unfold Count.unary Parse.unary; exact fail_erases
    · unfold Count.args Parse.args; exact fail_erases
    · unfold Count.argsRest Parse.argsRest; exact fail_erases
  | n + 1 => by
    have ih := exprsErase n
    constructor <;> intros
    · unfold Count.expr Parse.expr; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.disjRest Parse.disjRest; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.conjRest Parse.conjRest; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.neg Parse.neg; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.cmp Parse.cmp; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.sum Parse.sum; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.sumRest Parse.sumRest; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.termRest Parse.termRest; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.unary Parse.unary; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.args Parse.args; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]
    · unfold Count.argsRest Parse.argsRest; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, lit_erases, lits_erases _ _, deeper_erases _ _, pushE_erases _, ih.expr _, ih.disjRest _ _, ih.conjRest _ _, ih.neg _, ih.cmp _, ih.sum _, ih.sumRest _ _, ih.termRest _ _, ih.unary _, ih.args _, ih.argsRest _ _]

theorem exprOf_erases {p : C Nat} {q : Parse.P Nat} (h : Erases p q) : Erases (exprOf p) (Parse.exprOf q) := by unfold exprOf Parse.exprOf; erases [h]
theorem pushP_erases (n : PNode) : Erases (pushP n) (Parse.pushP n) := by unfold pushP Parse.pushP; erases []
theorem local'_erases (x : String) (o : Nat) : Erases (local' x o) (Parse.local' x o) := by unfold local' Parse.local'; erases []

/-- PatsErase, with one fuel. -/
structure PatsErase (n : Nat) : Prop where
  pattern : ∀ (d : Nat), Erases (Count.pattern n d) (Parse.pattern n d)
  alts : ∀ (d : Nat) (acc : Array Nat), Erases (Count.alts n d acc) (Parse.alts n d acc)
  pseq : ∀ (d : Nat), Erases (Count.pseq n d) (Parse.pseq n d)
  parts : ∀ (d : Nat) (acc : Array Nat), Erases (Count.parts n d acc) (Parse.parts n d acc)
  prep : ∀ (d : Nat), Erases (Count.prep n d) (Parse.prep n d)
  prim : ∀ (d : Nat), Erases (Count.prim n d) (Parse.prim n d)

theorem patsErase : ∀ n, PatsErase n
  | 0 => by
    constructor <;> intros
    · unfold Count.pattern Parse.pattern; exact fail_erases
    · unfold Count.alts Parse.alts; exact fail_erases
    · unfold Count.pseq Parse.pseq; exact fail_erases
    · unfold Count.parts Parse.parts; exact fail_erases
    · unfold Count.prep Parse.prep; exact fail_erases
    · unfold Count.prim Parse.prim; exact fail_erases
  | n + 1 => by
    have ih := patsErase n
    constructor <;> intros
    · unfold Count.pattern Parse.pattern; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]
    · unfold Count.alts Parse.alts; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]
    · unfold Count.pseq Parse.pseq; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]
    · unfold Count.parts Parse.parts; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]
    · unfold Count.prep Parse.prep; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]
    · unfold Count.prim Parse.prim; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, isDots_erases, deeper_erases _ _, pushP_erases _, local'_erases _ _, exprOf_erases ((exprsErase _).sum _), ih.pattern _, ih.alts _ _, ih.pseq _, ih.parts _ _, ih.prep _, ih.prim _]

theorem patOf_erases (n : Nat) : Erases (patOf n) (Parse.patOf n) := by unfold patOf Parse.patOf; erases [(patsErase n).pattern _]
theorem attrArgs_erases (fuel : Nat) (start : Nat) : ∀ (n : Nat) (acc : Array Value), Erases (attrArgs fuel start n acc) (Parse.attrArgs fuel start n acc)
  | 0, _ => by unfold attrArgs Parse.attrArgs; exact fail_erases
  | n + 1, _ => by unfold attrArgs Parse.attrArgs; erases [attrArgs_erases fuel start n _]
theorem attributes_erases (fuel : Nat) : ∀ (n : Nat) (dep : Bool) (first : Option Nat), Erases (attributes fuel n dep first) (Parse.attributes fuel n dep first)
  | 0, _, _ => by unfold attributes Parse.attributes; exact fail_erases
  | n + 1, _, _ => by unfold attributes Parse.attributes; erases [isNext_erases _, attrArgs_erases _ _ _ _, attributes_erases fuel n _ _]
theorem pushT_erases (n : TNode) : Erases (pushT n) (Parse.pushT n) := by unfold pushT Parse.pushT; erases []
theorem typeDeeper_erases (d : Nat) (o : Nat) : Erases (typeDeeper d o) (Parse.typeDeeper d o) := by unfold typeDeeper Parse.typeDeeper; erases []
theorem fieldKey_erases (w : String) : Erases (fieldKey w) (Parse.fieldKey w) := by unfold fieldKey Parse.fieldKey; erases []
theorem spreadName_erases : Erases (spreadName) (Parse.spreadName) := by unfold spreadName Parse.spreadName; erases []
theorem isSpread_erases : Erases (isSpread) (Parse.isSpread) := by unfold isSpread Parse.isSpread; erases []

/-- TypesErase, with one fuel. -/
structure TypesErase (n : Nat) : Prop where
  type : ∀ (d : Nat), Erases (Count.type n d) (Parse.type n d)
  atoms : ∀ (d : Nat) (acc : Array Nat), Erases (Count.atoms n d acc) (Parse.atoms n d acc)
  atom : ∀ (d : Nat), Erases (Count.atom n d) (Parse.atom n d)
  record : ∀ (d : Nat) (c : Bool), Erases (Count.record n d c) (Parse.record n d c)
  members : ∀ (d : Nat) (ms : Array Mem), Erases (Count.members n d ms) (Parse.members n d ms)
  variant : ∀ (d : Nat) (c : Bool) (o : Nat), Erases (Count.variant n d c o) (Parse.variant n d c o)
  cases : ∀ (d : Nat) (as : Array Alt), Erases (Count.cases n d as) (Parse.cases n d as)

theorem typesErase : ∀ n, TypesErase n
  | 0 => by
    constructor <;> intros
    · unfold Count.type Parse.type; exact fail_erases
    · unfold Count.atoms Parse.atoms; exact fail_erases
    · unfold Count.atom Parse.atom; exact fail_erases
    · unfold Count.record Parse.record; exact fail_erases
    · unfold Count.members Parse.members; exact fail_erases
    · unfold Count.variant Parse.variant; exact fail_erases
    · unfold Count.cases Parse.cases; exact fail_erases
  | n + 1 => by
    have ih := typesErase n
    constructor <;> intros
    · unfold Count.type Parse.type; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.atoms Parse.atoms; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.atom Parse.atom; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.record Parse.record; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.members Parse.members; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.variant Parse.variant; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]
    · unfold Count.cases Parse.cases; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, attributes_erases _ _ _ _, pushT_erases _, typeDeeper_erases _ _, fieldKey_erases _, spreadName_erases, isSpread_erases, ih.type _, ih.atoms _ _, ih.atom _, ih.record _ _, ih.members _ _, ih.variant _ _ _, ih.cases _ _]

theorem cond_erases (n : Nat) : Erases (cond n) (Parse.cond n) := by unfold cond Parse.cond; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, exprOf_erases ((exprsErase _).expr _)]
theorem conds_erases (m : Nat) (stop : String → Bool) : ∀ (n : Nat) (acc : Array Cond), Erases (conds m stop n acc) (Parse.conds m stop n acc)
  | 0, _ => by unfold conds Parse.conds; exact fail_erases
  | n + 1, _ => by unfold conds Parse.conds; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, cond_erases _, conds_erases m stop n _]

/-- BindersErase, with one fuel. -/
structure BindersErase (n : Nat) : Prop where
  binder : ∀ (d : Nat), Erases (Count.binder n d) (Parse.binder n d)
  subs : ∀ (d : Nat) (acc : List Sub), Erases (Count.subs n d acc) (Parse.subs n d acc)

theorem bindersErase : ∀ n, BindersErase n
  | 0 => by
    constructor <;> intros
    · unfold Count.binder Parse.binder; exact fail_erases
    · unfold Count.subs Parse.subs; exact fail_erases
  | n + 1 => by
    have ih := bindersErase n
    constructor <;> intros
    · unfold Count.binder Parse.binder; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, deeper_erases _ _, local'_erases _ _, ih.binder _, ih.subs _ _]
    · unfold Count.subs Parse.subs; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, deeper_erases _ _, local'_erases _ _, ih.binder _, ih.subs _ _]

theorem clause_erases (n : Nat) (o : Nat) : Erases (clause n o) (Parse.clause n o) := by unfold clause Parse.clause; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, (bindersErase _).binder _, conds_erases _ _ _ _]
theorem examples_erases (m : Nat) : ∀ (n : Nat) (ok : Option Bool) (acc : Array Example), Erases (examples m n ok acc) (Parse.examples m n ok acc)
  | 0, _, _ => by unfold examples Parse.examples; exact fail_erases
  | n + 1, some _, _ => by unfold examples Parse.examples; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, examples_erases m n _ _]
  | n + 1, none, _ => by unfold examples Parse.examples; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, examples_erases m n _ _]
theorem clauses_erases (m : Nat) : ∀ (n : Nat) (acc : Array Clause), Erases (clauses m n acc) (Parse.clauses m n acc)
  | 0, _ => by unfold clauses Parse.clauses; exact fail_erases
  | n + 1, _ => by unfold clauses Parse.clauses; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, clause_erases _ _, clauses_erases m n _]
theorem rule_erases (n : Nat) (o : Nat) : Erases (rule n o) (Parse.rule n o) := by unfold rule Parse.rule; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, clauses_erases _ _ _, examples_erases _ _ _ _]
theorem params_erases : ∀ (n : Nat) (acc : Array String), Erases (params n acc) (Parse.params n acc)
  | 0, _ => by unfold params Parse.params; exact fail_erases
  | n + 1, _ => by unfold params Parse.params; erases [params_erases n _]
theorem typeDef_erases (n : Nat) (o : Nat) (dep : Bool) : Erases (typeDef n o dep) (Parse.typeDef n o dep) := by unfold typeDef Parse.typeDef; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, upperName_erases _, params_erases _ _, (typesErase _).type _, rule_erases _ _]
theorem fnParams_erases : ∀ (n : Nat) (acc : Array String), Erases (fnParams n acc) (Parse.fnParams n acc)
  | 0, _ => by unfold fnParams Parse.fnParams; exact fail_erases
  | n + 1, _ => by unfold fnParams Parse.fnParams; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, local'_erases _ _, fnParams_erases n _]
theorem fnDef_erases (n : Nat) (o : Nat) : Erases (fnDef n o) (Parse.fnDef n o) := by unfold fnDef Parse.fnDef; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, fnParams_erases _ _, exprOf_erases ((exprsErase _).expr _)]
theorem patDef_erases (n : Nat) (o : Nat) : Erases (patDef n o) (Parse.patDef n o) := by unfold patDef Parse.patDef; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, str_erases, patOf_erases _, conds_erases _ _ _ _]
theorem citem_erases : Erases (citem) (Parse.citem) := by unfold citem Parse.citem; erases []
theorem citems_erases : ∀ (n : Nat) (acc : Array CItem), Erases (citems n acc) (Parse.citems n acc)
  | 0, _ => by unfold citems Parse.citems; exact fail_erases
  | n + 1, _ => by unfold citems Parse.citems; erases [isNext_erases _, citem_erases, citems_erases n _]
theorem charsDef_erases (n : Nat) (o : Nat) : Erases (charsDef n o) (Parse.charsDef n o) := by unfold charsDef Parse.charsDef; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, citem_erases, citems_erases _ _]
theorem module_erases : Erases (module) (Parse.module) := by unfold module Parse.module; erases []
theorem importNames_erases : ∀ (n : Nat) (acc : Array (String × Nat)), Erases (importNames n acc) (Parse.importNames n acc)
  | 0, _ => by unfold importNames Parse.importNames; exact fail_erases
  | n + 1, _ => by unfold importNames Parse.importNames; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, upperName_erases _, importNames_erases n _]
theorem importDef_erases (n : Nat) (o : Nat) : Erases (importDef n o) (Parse.importDef n o) := by unfold importDef Parse.importDef; erases [isNext_erases _, punct_erases _, isWord_erases _, keyword_erases _, name_erases _, module_erases, importNames_erases _ _]
theorem items_erases (m : Nat) : ∀ (n : Nat) (f : File), Erases (items m n f) (Parse.items m n f)
  | 0, _ => by unfold items Parse.items; exact fail_erases
  | n + 1, _ => by unfold items Parse.items; erases [attributes_erases _ _ _ _, typeDef_erases _ _ _, importDef_erases _ _, fnDef_erases _ _, patDef_erases _ _, charsDef_erases _ _, items_erases m n _]

end Count

theorem parseFromC_eq (t : Text) (o : Nat) : (parseFromC t o).1 = parseFrom t o := by
  unfold parseFromC parseFrom
  split
  · rfl
  · dsimp only
    have h := Count.items_erases (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o }
    rw [← h]
    cases Count.items (16 * (t.length + 2)) (16 * (t.length + 2)) {} { rest := t, off := o } with
    | mk r n => cases r <;> rfl

/-- **The counted parser gives what `parse` gives**, file or error. -/
theorem parseC_eq (input : Text) : (parseC input).1 = parse input := by
  unfold parseC parse
  split
  · exact parseFromC_eq _ _
  · split
    · next r h => exact (h r rfl).elim
    · exact parseFromC_eq _ _

end Haus.Compiled
