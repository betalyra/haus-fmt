import Haus.Layout.Format
import Haus.Layout.CompactRoundTrip
import Haus.Layout.PrettyRoundTrip
import Haus.Sound.Values

/-!
# The formatter keeps the values: pretty, compact and minimised (spec §11)

`format L .pretty o input`, `format L .compact o input` and
`format L .minimised o input`, when they give a text, give one that parses to
exactly the values of the input, in the same order (`parse_format_pretty`,
`parse_format_compact`, `parse_format_minimised`): keys, numbers, strings and
byte strings as spelled in the input (§11: spellings kept), and in pretty
with comments, blank lines, block strings and inline scalar arrays / flat
payloads kept.

The proof is the compact and pretty round trips of values
(`Haus.Layout.CompactRoundTrip`, `Haus.Layout.PrettyRoundTrip`) with the
tree's leaves and gaps in place of the canonical ones: by induction on the
grammar's derivation of each value of the input (which holds the limits:
nesting, unique keys, tags), the formatted tree is derived too. A leaf's
spelling is derived for its value because `read` checked it (`Node.ok`: the
spelling read again alone by the parser's reader for its kind), and the
reader for it is sound (`Haus.Sound`); a `"…"` string with a raw U+2028 or
U+2029, written with them escaped (`escapeSeps`), is still that string; and
every comment in a gap is derived as `WS` because `read` checked `File.gapsOk`
(each LF-cleaned line comment satisfies `LineBody`, each nested block comment
is accepted by `Parser.blockComment`, and no line comment is followed by
another comment on the same line).
-/

namespace Haus.Format
open Haus Grammar Layout RoundTrip Parser Sound

variable {L : Limits}

/-! ## Equality -/

mutual
theorem valueEq_sound : ∀ (a b : Value), valueEq a b = true → a = b
  | .num x, b, h => by cases b <;> simp_all [valueEq]
  | .str x, b, h => by cases b <;> simp_all [valueEq]
  | .bytes x, b, h => by cases b <;> simp_all [valueEq]
  | .arr xs, b, h => by
    cases b with
    | arr ys => rw [valuesEq_sound xs ys (by simpa [valueEq] using h)]
    | _ => simp [valueEq] at h
  | .record fs, b, h => by
    cases b with
    | record gs => rw [fieldsEq_sound fs gs (by simpa [valueEq] using h)]
    | _ => simp [valueEq] at h
  | .variant t xs, b, h => by
    cases b with
    | variant u ys =>
      simp only [valueEq, Bool.and_eq_true, beq_iff_eq] at h
      rw [h.1, valuesEq_sound xs ys h.2]
    | _ => simp [valueEq] at h

theorem valuesEq_sound : ∀ (xs ys : List Value), valuesEq xs ys = true → xs = ys
  | [], ys, h => by cases ys <;> simp_all [valuesEq]
  | x :: xs, ys, h => by
    cases ys with
    | nil => simp [valuesEq] at h
    | cons y ys =>
      simp only [valuesEq, Bool.and_eq_true] at h
      rw [valueEq_sound x y h.1, valuesEq_sound xs ys h.2]

theorem fieldsEq_sound : ∀ (fs gs : List (String × Value)), fieldsEq fs gs = true → fs = gs
  | [], gs, h => by cases gs <;> simp_all [fieldsEq]
  | (k, x) :: fs, gs, h => by
    cases gs with
    | nil => simp [fieldsEq] at h
    | cons g gs =>
      obtain ⟨l, y⟩ := g
      simp only [fieldsEq, Bool.and_eq_true, beq_iff_eq] at h
      rw [h.1.1, valueEq_sound x y h.1.2, fieldsEq_sound fs gs h.2]
end

/-! ## Leaves -/

theorem run_map_ok {α β : Type} {f : α → β} {p : P α} {s r : Text} {v : β} (h : (f <$> p).run s = .ok (v, r)) :
    ∃ a, p.run s = .ok (a, r) ∧ v = f a := by
  rw [run_map] at h
  cases hp : p.run s with
  | error e => simp [hp, Except.map] at h
  | ok ar =>
    obtain ⟨a, r'⟩ := ar
    simp only [hp, Except.map, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨a, rfl, rfl⟩

theorem readsAs_ok {p : P Value} {s : Text} {v : Value} (h : readsAs p s v = true) : p.run s = .ok (v, []) := by
  unfold readsAs at h
  split at h
  · rename_i w heq; rw [heq, valueEq_sound w v h]
  · simp at h

/-- No character of an escape is a line or paragraph separator: they are ASCII. -/
theorem escape_noSep {e : Text} {c : Char} (h : Escape e c) : ∀ x ∈ e, isLineSep x = false := by
  cases h with
  | unicode ds _ _ hds _ =>
    intro x hx
    simp only [List.mem_append, List.mem_cons, List.mem_nil_iff, or_false] at hx
    rcases hx with ((rfl | rfl | rfl) | hx) | rfl
    · decide
    · decide
    · decide
    · have hx := hds x hx
      have hle : x.toNat ≤ 102 := by
        simp only [isHexDigit, isDigit, Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq] at hx
        rcases hx with (⟨-, h⟩ | ⟨-, h⟩) | ⟨-, h⟩ <;>
          (have := Char.le_def.mp h; simp [UInt32.le_iff_toNat_le] at this; omega)
      simp only [isLineSep, Bool.and_eq_false_iff, decide_eq_false_iff_not]
      omega
    · decide
  | _ => decide

theorem escapeSeps_append (a b : Text) : escapeSeps (a ++ b) = escapeSeps a ++ escapeSeps b := by
  simp [escapeSeps]

theorem escapeSeps_id {t : Text} (h : ∀ x ∈ t, isLineSep x = false) : escapeSeps t = t := by
  induction t with
  | nil => rfl
  | cons c t ih =>
    simp only [escapeSeps, List.flatMap_cons] at ih ⊢
    rw [ih fun x hx => h x (by simp [hx]), ite_eq_right_iff.mpr (by simp [h c (by simp)])]
    rfl

/-- Escaping the separators of a `"…"` string's text keeps what it denotes. -/
theorem chars_escapeSeps {raw s : Text} (h : Chars BasicChar raw s) : Chars BasicChar (escapeSeps raw) s := by
  induction h with
  | nil => exact .nil
  | char c raw s hc _ ih =>
    rw [show c :: raw = [c] ++ raw from rfl, escapeSeps_append]
    by_cases hsep : isLineSep c = true
    · simpa [escapeSeps, hsep] using Chars.escape _ c _ _ (Pretty.unicode_escape c) ih
    · simpa [escapeSeps, hsep] using Chars.char c _ _ hc ih
  | escape e c raw s he _ ih =>
    rw [escapeSeps_append, escapeSeps_id (escape_noSep he)]
    exact .escape e c _ _ he ih

theorem basicString_escapeSeps {s : Text} {x : String} (h : BasicString L s x) : BasicString L (escapeSeps s) x := by
  cases h with
  | mk raw s' hc hl =>
    have : escapeSeps ('"' :: raw ++ ['"']) = '"' :: escapeSeps raw ++ ['"'] := by
      simp [escapeSeps, isLineSep]
    rw [this]
    exact .mk _ _ (chars_escapeSeps hc) hl

/-- A `"…"` string doesn't start with three quotes. -/
theorem basicString_take3 {s : Text} {x : String} (h : BasicString L s x) : s.take 3 ≠ ['"', '"', '"'] := by
  cases h with
  | mk raw s' hc _ =>
    cases hc with
    | nil => simp
    | char c raw s hc' _ =>
      intro h
      simp only [List.cons_append, List.take_succ_cons, List.cons.injEq] at h
      exact hc'.1 h.2.1
    | escape e c raw s he _ =>
      cases he <;> simp

/-- **A leaf as `read` checked it is derived for its value**, on one line, at any depth. -/
theorem leafOk_val {s : Text} {v : Value} (h : leafOk L s v = true) (n : Nat) : Val L n (leafLine s v) v := by
  cases v with
  | num x =>
    obtain ⟨lit, hs, hn, hv⟩ := number_sound L s [] _ (readsAs_ok h)
    simp only [List.append_nil] at hs; subst hs
    rw [hv]; exact .number n _ hn
  | str x =>
    simp only [leafOk] at h
    split at h
    · rename_i t0
      obtain ⟨y, heq, hv⟩ := run_map_ok (readsAs_ok h)
      injection hv with hv; subst hv
      obtain ⟨raw, hs, hb⟩ := blockString_sound L t0 [] _ heq
      have : leafLine ('"' :: '"' :: '"' :: t0) (.str x) = Canonical.string x := by
        simp [leafLine, basic]
      rw [this]
      cases hb with
      | mk _ _ _ _ ss _ _ _ _ _ hl => exact string_canonical _ hl n
    · rename_i t0 hnot
      obtain ⟨y, heq, hv⟩ := run_map_ok (readsAs_ok h)
      injection hv with hv; subst hv
      obtain ⟨raw, hs, hb⟩ := basicString_sound L t0 [] _ heq
      simp only [List.append_nil] at hs
      rw [← hs] at hb
      have : leafLine ('"' :: t0) (.str x) = escapeSeps ('"' :: t0) := by
        simp only [leafLine, basic, basicString_take3 hb, ite_false]
      rw [this]
      exact .string n _ _ (basicString_escapeSeps hb)
    · simp at h
  | bytes bs =>
    simp only [leafOk] at h
    split at h
    · rename_i t0
      obtain ⟨raw, bs', hs, hb, hl, hv⟩ := bytes_sound L t0 [] _ (readsAs_ok h)
      simp only [List.append_nil] at hs
      rw [hs, hv]
      simpa [leafLine] using Val.bytes n raw bs' hb hl
    · simp at h
  | _ => simp [leafOk] at h

/-! ## The parts of the tree -/

def Item.node : Item → Node
  | .mk v _ => v

def Field.key : Field → String
  | .mk k _ _ _ _ => k

def Field.node : Field → Node
  | .mk _ _ _ v _ => v

@[simp] theorem Item.node_mk (v : Node) (g : Gap) : (Item.mk v g).node = v := rfl
@[simp] theorem Field.key_mk (k : String) (g₁ g₂ : Gap) (v : Node) (g : Gap) : (Field.mk k g₁ g₂ v g).key = k := rfl
@[simp] theorem Field.node_mk (k : String) (g₁ g₂ : Gap) (v : Node) (g : Gap) : (Field.mk k g₁ g₂ v g).node = v := rfl

theorem Item.values_eq : ∀ xs : List Item, Item.values xs = xs.map fun x => x.node.value
  | [] => rfl
  | .mk _ _ :: xs => by simp [Item.values, Item.values_eq xs, Item.node]

theorem Field.values_eq : ∀ fs : List Field, Field.values fs = fs.map fun f => (f.key, f.node.value)
  | [] => rfl
  | .mk _ _ _ _ _ :: fs => by simp [Field.values, Field.values_eq fs, Field.key, Field.node]

theorem Item.ok_mem {xs : List Item} (h : Item.ok L xs = true) : ∀ x ∈ xs, x.node.ok L = true := by
  induction xs with
  | nil => simp
  | cons x xs ih =>
    obtain ⟨v, g⟩ := x
    simp only [Item.ok, Bool.and_eq_true] at h
    simp only [List.mem_cons, forall_eq_or_imp]
    exact ⟨h.1, ih h.2⟩

theorem Field.ok_mem {fs : List Field} (h : Field.ok L fs = true) : ∀ f ∈ fs, f.node.ok L = true := by
  induction fs with
  | nil => simp
  | cons f fs ih =>
    obtain ⟨k, g₁, g₂, v, g⟩ := f
    simp only [Field.ok, Bool.and_eq_true] at h
    simp only [List.mem_cons, forall_eq_or_imp]
    exact ⟨h.1, ih h.2⟩

theorem Item.sizeOf_node {x : Item} {xs : List Item} (h : x ∈ xs) : sizeOf x.node < sizeOf xs := by
  have := List.sizeOf_lt_of_mem h
  obtain ⟨v, g⟩ := x
  simp only [Item.node, Item.mk.sizeOf_spec] at this ⊢
  omega

theorem Field.sizeOf_node {f : Field} {fs : List Field} (h : f ∈ fs) : sizeOf f.node < sizeOf fs := by
  have := List.sizeOf_lt_of_mem h
  obtain ⟨k, g₁, g₂, v, g⟩ := f
  simp only [Field.node, Field.mk.sizeOf_spec] at this ⊢
  omega

/-! ## Derivations of the parts -/

theorem _root_.Haus.Grammar.ItemsFrom.vals {n : Nat} {t : Text} {xs : List Value} :
    ItemsFrom L n t xs → ∀ x ∈ xs, ∃ s, Val L n s x
  | .last _ _ _ _ hv _ => List.forall_mem_singleton.mpr ⟨_, hv⟩
  | .lastComma _ _ _ _ _ hv _ _ => List.forall_mem_singleton.mpr ⟨_, hv⟩
  | .cons _ _ _ _ _ _ _ hv _ _ hi => List.forall_mem_cons.mpr ⟨⟨_, hv⟩, hi.vals⟩

theorem _root_.Haus.Grammar.Items.vals {n : Nat} {t : Text} {xs : List Value} :
    Items L n t xs → ∀ x ∈ xs, ∃ s, Val L n s x
  | .empty _ _ _ => by simp
  | .some _ _ _ _ _ hi => hi.vals

/-- A field's key, derived as a key, and a derivation of its value. -/
def FieldDerived (L : Limits) (n : Nat) (kv : String × Value) : Prop :=
  (∃ k, Key L k kv.1) ∧ ∃ s, Val L n s kv.2

theorem _root_.Haus.Grammar.Field.derived {n : Nat} {t : Text} {f : String × Value} :
    Grammar.Field L n t f → FieldDerived L n f
  | .mk _ _ _ _ _ _ _ hk _ _ hv => ⟨⟨_, hk⟩, ⟨_, hv⟩⟩

theorem _root_.Haus.Grammar.FieldsFrom.derived {n : Nat} {t : Text} {fs : List (String × Value)} :
    FieldsFrom L n t fs → ∀ g ∈ fs, FieldDerived L n g
  | .last _ _ _ _ hf _ => List.forall_mem_singleton.mpr hf.derived
  | .lastComma _ _ _ _ _ hf _ _ => List.forall_mem_singleton.mpr hf.derived
  | .cons _ _ _ _ _ _ _ hf _ _ hi => List.forall_mem_cons.mpr ⟨hf.derived, hi.derived⟩

theorem _root_.Haus.Grammar.Fields.derived {n : Nat} {t : Text} {fs : List (String × Value)} :
    Fields L n t fs → ∀ g ∈ fs, FieldDerived L n g
  | .empty _ _ _ => by simp
  | .some _ _ _ _ _ hf => hf.derived

/-! ## Building the line from its parts -/

section
variable (sp : Spacing) (hsp : sp.Blank)
include hsp

theorem itemsFrom_build {n : Nat} : ∀ (x : Item) (xs : List Item),
    (∀ y ∈ x :: xs, Val L n (line sp y.node) y.node.value) →
    ItemsFrom L n (lineItems sp (x :: xs)) (Item.values (x :: xs))
  | .mk v g, [], h => by
    simpa [lineItems, Item.values] using ItemsFrom.last n (line sp v) [] _ (h (.mk v g) (by simp)) .nil
  | .mk v g, y :: ys, h => by
    have := ItemsFrom.cons n (line sp v) [] sp.comma _ _ _ (h (.mk v g) (by simp)) .nil (ws_blanks hsp.1)
      (itemsFrom_build y ys fun z hz => h z (by simp_all))
    simpa [lineItems, Item.values] using this

theorem items_build {n : Nat} : ∀ xs : List Item, (∀ y ∈ xs, Val L n (line sp y.node) y.node.value) →
    Items L n (lineItems sp xs) (Item.values xs)
  | [], _ => by simpa [lineItems, Item.values] using Items.empty (L := L) n [] .nil
  | x :: xs, h => by simpa using Items.some n [] _ _ .nil (itemsFrom_build sp hsp x xs h)

/-- A field `key: value` of the line, by its parts. -/
def FieldLine (L : Limits) (n : Nat) (sp : Spacing) (f : Field) : Prop :=
  Key L (Canonical.key f.key) f.key ∧ Val L n (line sp f.node) f.node.value

theorem fieldsFrom_build {n : Nat} : ∀ (f : Field) (fs : List Field) {e : Text}, WS e →
    (∀ g ∈ f :: fs, FieldLine L n sp g) → FieldsFrom L n (lineFields sp (f :: fs) ++ e) (Field.values (f :: fs))
  | .mk k g₁ g₂ v g, [], e, he, h => by
    obtain ⟨hk, hv⟩ := h (.mk k g₁ g₂ v g) (by simp)
    have := FieldsFrom.last n _ e (k, v.value)
      (Grammar.Field.mk n _ [] sp.colon _ k v.value hk .nil (ws_blanks hsp.2.1) hv) he
    simpa [lineFields, Field.values] using this
  | .mk k g₁ g₂ v g, f :: fs, e, he, h => by
    obtain ⟨hk, hv⟩ := h (.mk k g₁ g₂ v g) (by simp)
    have := FieldsFrom.cons n _ [] sp.comma _ (k, v.value) _
      (Grammar.Field.mk n _ [] sp.colon _ k v.value hk .nil (ws_blanks hsp.2.1) hv) .nil (ws_blanks hsp.1)
      (fieldsFrom_build f fs he fun z hz => h z (by simp_all))
    simpa [lineFields, Field.values] using this

theorem record_build {n : Nat} (fs : List Field) (hnd : ((Field.values fs).map Prod.fst).Nodup)
    (h : ∀ g ∈ fs, FieldLine L n sp g) : Record L n (lineRecord sp fs) (Field.values fs) := by
  cases fs with
  | nil =>
    simpa [lineRecord, lineFields, Field.values] using Record.mk (L := L) n [] [] (Fields.empty n [] .nil) hnd
  | cons f fs =>
    have := Record.mk n _ _ (Fields.some n sp.inner _ _ (ws_blanks hsp.2.2.1)
      (fieldsFrom_build sp hsp f fs (ws_blanks hsp.2.2.1) h)) hnd
    simpa [lineRecord] using this

/--
A record's fields written on a line, given that each field's value, derived
at some depth, is derived on its line too (the induction hypothesis).
-/
theorem record_of_fields {m : Nat} {r : Text} (fs : List Field)
    (ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → Val L n (line sp f.node) f.node.value)
    (hr : Record L m r (Field.values fs)) : Record L m (lineRecord sp fs) (Field.values fs) := by
  cases hr with
  | mk _ inner _ hf hnd =>
    refine record_build sp hsp fs hnd fun f hf' => ?_
    have hmem : (f.key, f.node.value) ∈ Field.values fs := by
      rw [Field.values_eq]; exact List.mem_map.mpr ⟨f, hf', rfl⟩
    obtain ⟨⟨k, hk⟩, ⟨s, hv⟩⟩ := hf.derived _ hmem
    exact ⟨key_canonical hk, ih f hf' hv⟩

theorem items_of_items {m : Nat} {r : Text} (xs : List Item)
    (ih : ∀ x ∈ xs, ∀ {n : Nat} {t : Text}, Val L n t x.node.value → Val L n (line sp x.node) x.node.value)
    (hi : Items L m r (Item.values xs)) : Items L m (lineItems sp xs) (Item.values xs) := by
  refine items_build sp hsp xs fun x hx => ?_
  have hmem : x.node.value ∈ Item.values xs := by
    rw [Item.values_eq]; exact List.mem_map.mpr ⟨x, hx, rfl⟩
  obtain ⟨s, hv⟩ := hi.vals _ hmem
  exact ih x hx hv

end

/-! ## The induction -/

theorem val_record' {n : Nat} {t : Text} {fs : List (String × Value)} (h : Val L n t (.record fs)) :
    ∃ m, n = m + 1 ∧ Record L m t fs := by
  cases h with
  | record m _ _ hr => exact ⟨m, rfl, hr⟩

/-- **The line of a tree is derived for its value** wherever the value is (at the same depth). -/
theorem Node.line_val (sp : Spacing) (hsp : sp.Blank) :
    ∀ (node : Node), node.ok L = true → ∀ {n : Nat} {t : Text}, Val L n t node.value → Val L n (line sp node) node.value
  | .leaf s v, hok, n, _, _ => by simpa [line, Node.value] using leafOk_val hok n
  | .bare tag, _, n, t, hv => by
    generalize hw : (Node.bare tag).value = w at hv
    cases hv with
    | tag _ t' ht hl =>
      simp only [Node.value, Value.variant.injEq] at hw
      obtain ⟨rfl, -⟩ := hw
      simpa [line, Node.value] using Val.tag n _ ht hl
    | payload _ _ _ _ _ _ _ _ _ hxs =>
      simp only [Node.value, Value.variant.injEq] at hw
      exact absurd hw.2.symm hxs
    | recordPayload => simp [Node.value] at hw
    | _ => simp [Node.value] at hw
  | .arr g xs, hok, n, t, hv => by
    have ih : ∀ x ∈ xs, ∀ {n : Nat} {t : Text}, Val L n t x.node.value → Val L n (line sp x.node) x.node.value :=
      fun x hx _ _ h =>
        have : sizeOf x.node < sizeOf (Node.arr g xs) := by have := Item.sizeOf_node hx; simp only [Node.arr.sizeOf_spec]; omega
        Node.line_val sp hsp x.node (Item.ok_mem hok x hx) h
    generalize hw : (Node.arr g xs).value = w at hv
    cases hv with
    | array m inner ys hi =>
      simp only [Node.value, Value.arr.injEq] at hw
      subst hw
      simpa [line, Node.value] using Val.array m _ _ (items_of_items sp hsp xs ih hi)
    | _ => simp [Node.value] at hw
  | .record g fs, hok, n, t, hv => by
    have ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → Val L n (line sp f.node) f.node.value :=
      fun f hf _ _ h =>
        have : sizeOf f.node < sizeOf (Node.record g fs) := by have := Field.sizeOf_node hf; simp only [Node.record.sizeOf_spec]; omega
        Node.line_val sp hsp f.node (Field.ok_mem hok f hf) h
    generalize hw : (Node.record g fs).value = w at hv
    cases hv with
    | record m r gs hr =>
      simp only [Node.value, Value.record.injEq] at hw
      subst hw
      simpa [line, Node.value] using Val.record m _ _ (record_of_fields sp hsp fs ih hr)
    | _ => simp [Node.value] at hw
  | .braces tag g fs, hok, n, t, hv => by
    have ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → Val L n (line sp f.node) f.node.value :=
      fun f hf _ _ h =>
        have : sizeOf f.node < sizeOf (Node.braces tag g fs) := by have := Field.sizeOf_node hf; simp only [Node.braces.sizeOf_spec]; omega
        Node.line_val sp hsp f.node (Field.ok_mem hok f hf) h
    generalize hw : (Node.braces tag g fs).value = w at hv
    cases hv with
    | payload m t' sp' inner xs ht hl _ hi _ =>
      simp only [Node.value, Value.variant.injEq] at hw
      obtain ⟨rfl, rfl⟩ := hw
      obtain ⟨s, hs⟩ := hi.vals (.record (Field.values fs)) (by simp)
      obtain ⟨k, rfl, hr⟩ := val_record' hs
      have := Val.recordPayload (k + 1) t' sp.tag _ _ ht hl hsp.2.2.2
        ((record_of_fields sp hsp fs ih hr).mono (k + 1) (by omega))
      simpa [line, Node.value] using this
    | recordPayload m t' sp' r gs ht hl _ hr =>
      simp only [Node.value, Value.variant.injEq, List.cons.injEq, Value.record.injEq, and_true] at hw
      obtain ⟨rfl, rfl⟩ := hw
      simpa [line, Node.value] using
        Val.recordPayload m t' sp.tag _ _ ht hl hsp.2.2.2 (record_of_fields sp hsp fs ih hr)
    | _ => simp [Node.value] at hw
  | .args tag g xs, hok, n, t, hv => by
    have hok' : Item.ok L xs = true := by simp [Node.ok] at hok; exact hok.2
    have hne : xs ≠ [] := by simp [Node.ok] at hok; exact hok.1
    have ih : ∀ x ∈ xs, ∀ {n : Nat} {t : Text}, Val L n t x.node.value → Val L n (line sp x.node) x.node.value :=
      fun x hx _ _ h =>
        have : sizeOf x.node < sizeOf (Node.args tag g xs) := by have := Item.sizeOf_node hx; simp only [Node.args.sizeOf_spec]; omega
        Node.line_val sp hsp x.node (Item.ok_mem hok' x hx) h
    generalize hw : (Node.args tag g xs).value = w at hv
    by_cases hrec : ∃ g' fs after, xs = [.mk (.record g' fs) after]
    · -- `Tag({ … })` is written `Tag { … }`
      obtain ⟨g', fs, after, hxs⟩ := hrec
      have hokfs : Field.ok L fs = true := by subst hxs; simpa [Item.ok, Node.ok] using hok'
      have ihf : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → Val L n (line sp f.node) f.node.value :=
        fun f hf _ _ h =>
          have : sizeOf f.node < sizeOf (Node.args tag g xs) := by
            have := Field.sizeOf_node hf
            subst hxs
            simp only [Node.args.sizeOf_spec, List.cons.sizeOf_spec, List.nil.sizeOf_spec, Item.mk.sizeOf_spec,
              Node.record.sizeOf_spec]
            omega
          Node.line_val sp hsp f.node (Field.ok_mem hokfs f hf) h
      subst hxs
      cases hv with
      | payload m t' sp' inner ys ht hl _ hi _ =>
        simp only [Node.value, Item.values, Value.variant.injEq] at hw
        obtain ⟨rfl, rfl⟩ := hw
        obtain ⟨s, hs⟩ := hi.vals (.record (Field.values fs)) (by simp)
        obtain ⟨k, rfl, hr⟩ := val_record' hs
        have := Val.recordPayload (k + 1) t' sp.tag _ _ ht hl hsp.2.2.2
          ((record_of_fields sp hsp fs ihf hr).mono (k + 1) (by omega))
        simpa [line, Node.value, Item.values] using this
      | recordPayload m t' sp' r gs ht hl _ hr =>
        simp only [Node.value, Item.values, Value.variant.injEq, List.cons.injEq, Value.record.injEq, and_true] at hw
        obtain ⟨rfl, rfl⟩ := hw
        simpa [line, Node.value, Item.values] using
          Val.recordPayload m t' sp.tag _ _ ht hl hsp.2.2.2 (record_of_fields sp hsp fs ihf hr)
      | _ => simp [Node.value, Item.values] at hw
    · have hline : line sp (.args tag g xs) = tag.toList ++ '(' :: lineItems sp xs ++ [')'] := by
        rcases xs with _ | ⟨⟨v, a⟩, _ | ⟨y, ys⟩⟩
        · exact absurd rfl hne
        · cases v with
          | record g' fs => exact absurd ⟨g', fs, a, rfl⟩ hrec
          | _ => simp [line]
        · simp [line]
      cases hv with
      | payload m t' sp' inner ys ht hl _ hi hys =>
        simp only [Node.value, Value.variant.injEq] at hw
        obtain ⟨rfl, rfl⟩ := hw
        rw [hline]
        simpa [Node.value] using Val.payload m t' [] _ _ ht hl (by simp) (items_of_items sp hsp xs ih hi) hys
      | recordPayload m t' sp' r gs ht hl _ hr =>
        simp only [Node.value, Value.variant.injEq] at hw
        obtain ⟨-, hvs⟩ := hw
        rcases xs with _ | ⟨⟨v, a⟩, _ | ⟨⟨w, b⟩, ys⟩⟩
        · simp [Item.values] at hvs
        · simp only [Item.values, List.cons.injEq, and_true] at hvs
          cases v with
          | record g' fs => exact absurd ⟨g', fs, a, rfl⟩ hrec
          | leaf s w =>
            simp only [Node.value] at hvs
            subst hvs
            simp [Item.ok, Node.ok, leafOk] at hok'
          | _ => simp [Node.value] at hvs
        · simp [Item.values] at hvs
      | tag _ _ _ _ =>
        simp only [Node.value, Value.variant.injEq] at hw
        rcases xs with _ | ⟨⟨v, a⟩, ys⟩
        · exact absurd rfl hne
        · simp [Item.values] at hw
      | _ => simp [Node.value] at hw
termination_by node => sizeOf node
decreasing_by
  all_goals
    simp only [Node.arr.sizeOf_spec, Node.record.sizeOf_spec, Node.braces.sizeOf_spec, Node.args.sizeOf_spec] at *
    omega

/-! ## Files -/

theorem fileItems_build (sp : Spacing) : ∀ (x : Item) (xs : List Item),
    (∀ y ∈ x :: xs, Val L L.maxDepth (line sp y.node) y.node.value) →
      FileItems L ((x :: xs).flatMap (streamLine sp)) (Item.values (x :: xs))
  | .mk v g, [], h => by
    simpa [Item.values, streamLine] using FileItems.lastComma _ [] ['\n'] _ (h (.mk v g) (by simp)) .nil wsEnd_lf
  | .mk v g, y :: ys, h => by
    have := FileItems.cons _ [] ['\n'] _ _ _ (h (.mk v g) (by simp)) .nil (by simpa using WS.newline ['\n'] [] .lf .nil)
      (fileItems_build sp y ys fun z hz => h z (by simp_all))
    simpa [Item.values, streamLine] using this

/-- Top-level items one per line, each derived on its line, are a file with exactly their values. -/
theorem file_build (sp : Spacing) (stream : Bool) : ∀ {xs : List Item},
    (∀ y ∈ xs, Val L L.maxDepth (line sp y.node) y.node.value) →
    Grammar.File L (lineItemsFile sp stream xs) (Item.values xs)
  | [], _ => by simpa [lineItemsFile, Item.values] using Grammar.File.empty (L := L) [] [] (.inl rfl) (.ws [] .nil)
  | [.mk v g], h => by
    cases stream
    · simpa [lineItemsFile, Item.values] using
        Grammar.File.values [] [] _ _ (.inl rfl) .nil (FileItems.last _ ['\n'] _ (h (.mk v g) (by simp)) wsEnd_lf)
    · simpa [lineItemsFile] using Grammar.File.values [] [] _ _ (.inl rfl) .nil (fileItems_build sp (.mk v g) [] h)
  | x :: y :: ys, h => by
    simpa [lineItemsFile] using Grammar.File.values [] [] _ _ (.inl rfl) .nil (fileItems_build sp x (y :: ys) h)

/-- What `read` gives: the parser's values, leaves that read as their values, and valid gaps. -/
theorem read_ok {input : Text} {f : File} (h : read L input = .ok f) :
    Parser.parse L input = .ok f.values ∧ Item.ok L f.items = true ∧ f.gapsOk = true := by
  unfold read at h
  split at h
  · simp at h
  · rename_i vs hp
    split at h
    · rename_i f' _
      split at h
      · rename_i hc
        simp only [Except.ok.injEq] at h
        subst h
        simp only [Bool.and_eq_true] at hc
        rw [valuesEq_sound _ _ hc.1.1]
        exact ⟨hp, hc.1.2, hc.2⟩
      · simp at h
    · simp at h

/-- **A document written in a one-line layout parses to the values it was read with.** -/
theorem parse_lineFile (sp : Spacing) (hsp : sp.Blank) (stream : Bool) {input : Text} {f : File}
    (h : read L input = .ok f) : Parser.parse L (lineFile sp stream f) = Parser.parse L input := by
  obtain ⟨hp, hok, -⟩ := read_ok h
  rw [hp]
  have hvals := File.vals ((parse_correct L input f.values).mp hp)
  refine (parse_correct L _ _).mpr (file_build sp stream fun y hy => ?_)
  have hmem : y.node.value ∈ f.values := by
    simp only [File.values, Item.values_eq]; exact List.mem_map.mpr ⟨y, hy, rfl⟩
  obtain ⟨s, hs⟩ := hvals _ hmem
  exact Node.line_val sp hsp y.node (Item.ok_mem hok y hy) hs

/--
**Compact keeps the values** (§11): when the formatter writes a text in the
compact layout, it parses to the values of the input, in the same order.
-/
theorem parse_format_compact {o : Options} {input out : Text} (h : format L .compact o input = .ok out) :
    Parser.parse L out = Parser.parse L input := by
  unfold format at h
  cases hr : read L input with
  | error e => rw [hr] at h; cases h
  | ok f =>
    rw [hr] at h
    obtain ⟨rfl, _⟩ := Layout.fitText_ok h
    simp only [File.format]
    exact parse_lineFile _ Spacing.spaced_blank _ hr

/-- **Minimised keeps the values** (§11), as compact does. -/
theorem parse_format_minimised {o : Options} {input out : Text} (h : format L .minimised o input = .ok out) :
    Parser.parse L out = Parser.parse L input := by
  unfold format at h
  cases hr : read L input with
  | error e => rw [hr] at h; cases h
  | ok f =>
    rw [hr] at h
    obtain ⟨rfl, _⟩ := Layout.fitText_ok h
    simp only [File.format]
    exact parse_lineFile _ Spacing.tight_blank _ hr

/-! ## Pretty: whitespace and comments -/

theorem ws_append {a b : Text} (ha : WS a) (hb : WS b) : WS (a ++ b) := by
  induction ha with
  | nil => exact hb
  | blank c r hc _ ih => exact .blank c _ hc ih
  | newline nl r hn _ ih => simpa [List.append_assoc] using WS.newline nl _ hn ih
  | lineComment body nl r hbody hn _ ih => simpa [List.append_assoc] using WS.lineComment body nl _ hbody hn ih
  | blockComment c r hc _ ih => simpa [List.append_assoc] using WS.blockComment c _ hc ih

theorem ws_lf : WS ['\n'] := by
  simpa using WS.newline ['\n'] [] .lf .nil

theorem blankLine_ws (first blank : Bool) : WS (blankLine first blank) := by
  unfold blankLine
  split
  · exact ws_lf
  · exact .nil

theorem commentOk_sound {t : Text} (h : commentOk t = true) :
    (isLineComment t = true ∧ ∃ body, clean t = ['/', '/'] ++ body ∧ LineBody body) ∨
    (isLineComment t = false ∧ BlockComment (clean t)) := by
  unfold commentOk at h
  unfold isLineComment
  split at h
  · rename_i body hc
    left
    refine ⟨by simp [hc], body, hc, ?_⟩
    intro c hm
    have h1 := List.all_eq_true.mp h c hm
    simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq, Bool.not_eq_true'] at h1
    exact h1
  · rename_i rest hc
    split at h
    · rename_i hb
      right
      refine ⟨by simp [hc], ?_⟩
      obtain ⟨x, hx, hscan⟩ := Sound.blockComment_scan rest 1 rest [] (by omega) hb
      simp only [List.append_nil] at hx
      subst hx
      simpa [hc] using hscan.blockComment
    · simp at h
  · simp at h

theorem comment_nl_ws {t : Text} (h : commentOk t = true) : WS (clean t ++ ['\n']) := by
  rcases commentOk_sound h with ⟨-, body, hc, hbody⟩ | ⟨-, hbc⟩
  · rw [hc]
    simpa [List.append_assoc] using WS.lineComment body ['\n'] [] hbody .lf .nil
  · exact WS.blockComment (clean t) ['\n'] hbc ws_lf

theorem commentLines_ws {ind : Text} (hind : Blank ind) :
    ∀ (first multi : Bool) (cs : List (Text × Ws)),
      (∀ p ∈ cs, commentOk p.1 = true) → WS (commentLines ind first multi cs)
  | _, _, [], _ => .nil
  | first, multi, (t, w) :: cs, h => by
    have ht : commentOk t = true := h (t, w) (by simp)
    have hcs : ∀ p ∈ cs, commentOk p.1 = true := fun p hp => h p (by simp [hp])
    have h1 := ws_append (blankLine_ws first (w == .blank || multi)) (ws_blanks hind)
    have h2 := ws_append (comment_nl_ws ht) (commentLines_ws hind false false cs hcs)
    simpa [commentLines, List.append_assoc] using ws_append h1 h2

/-- Every comment is valid, and no line comment is immediately followed by another comment with `Ws.none`. -/
def TrailingOk : List (Text × Ws) → Prop
  | [] => True
  | (t, _) :: cs =>
    commentOk t = true ∧
    (match cs with
     | (_, .none) :: _ => isLineComment t = false
     | _ => True) ∧
    TrailingOk cs

theorem TrailingOk.all_ok : ∀ {cs : List (Text × Ws)}, TrailingOk cs → ∀ p ∈ cs, commentOk p.1 = true
  | [], _, _, hp => by simp at hp
  | (t, w) :: cs, ⟨ht, _, hrest⟩, p, hp => by
    rcases List.mem_cons.mp hp with rfl | hp
    · exact ht
    · exact hrest.all_ok p hp

theorem trailing_ws {cs : List (Text × Ws)} (h : TrailingOk cs) :
    WS (trailingText (trailing cs).1 ++ ['\n']) ∧ ∀ p ∈ (trailing cs).2, commentOk p.1 = true := by
  induction cs with
  | nil => exact ⟨ws_lf, by simp [trailing]⟩
  | cons p cs ih =>
    obtain ⟨t, w⟩ := p
    cases w with
    | line => exact ⟨ws_lf, by simpa [trailing] using h.all_ok⟩
    | blank => exact ⟨ws_lf, by simpa [trailing] using h.all_ok⟩
    | none =>
      obtain ⟨ht, hnext, hrest⟩ := h
      unfold trailing
      split
      · refine ⟨?_, hrest.all_ok⟩
        simpa [trailingText] using WS.blank ' ' _ rfl (comment_nl_ws ht)
      · cases cs with
        | nil =>
          refine ⟨?_, by simp [trailing]⟩
          simpa [trailingText, trailing] using WS.blank ' ' _ rfl (comment_nl_ws ht)
        | cons p' cs' =>
          obtain ⟨t', w'⟩ := p'
          cases w' with
          | none =>
            obtain ⟨hws, hown⟩ := ih hrest
            have hbc : BlockComment (clean t) := by
              rcases commentOk_sound ht with ⟨hl, _⟩ | ⟨-, hbc⟩
              · simp [hl] at hnext
              · exact hbc
            have hfirst : WS (' ' :: clean t) :=
              WS.blank ' ' _ rfl (by simpa using WS.blockComment (clean t) [] hbc .nil)
            refine ⟨?_, hown⟩
            simpa [trailingText, List.append_assoc] using ws_append hfirst hws
          | line =>
            refine ⟨?_, hrest.all_ok⟩
            simpa [trailingText, trailing] using WS.blank ' ' _ rfl (comment_nl_ws ht)
          | blank =>
            refine ⟨?_, hrest.all_ok⟩
            simpa [trailingText, trailing] using WS.blank ' ' _ rfl (comment_nl_ws ht)

theorem Ws.max_ne_none_left {a b : Ws} (ha : a ≠ .none) : a.max b ≠ .none := by
  cases a <;> cases b <;> simp_all [Ws.max]

theorem Ws.max_ne_none_right {a b : Ws} (hb : b ≠ .none) : a.max b ≠ .none := by
  cases a <;> cases b <;> simp_all [Ws.max]

theorem Gap.okAux_mono {g : Gap} : ∀ {al : Bool}, Gap.okAux false al g = true → Gap.okAux true al g = true := by
  induction g with
  | nil => intro al h; cases al <;> simp [Gap.okAux] at h ⊢
  | cons p g ih =>
    intro al h
    cases p with
    | ws w => cases w <;> exact ih h
    | comment t =>
      simp only [Gap.okAux, Bool.and_eq_true] at h ⊢
      exact ⟨h.1, ih h.2⟩

theorem Gap.okAux_append {b : Bool} {g₁ g₂ : Gap} :
    ∀ {al : Bool}, Gap.okAux false al g₁ = true → Gap.okAux b false g₂ = true → Gap.okAux b al (g₁ ++ g₂) = true := by
  induction g₁ with
  | nil =>
    intro al h₁ h₂
    cases al with
    | false => simpa using h₂
    | true => simp [Gap.okAux] at h₁
  | cons p g₁ ih =>
    intro al h₁ h₂
    cases p with
    | ws w => cases w <;> exact ih h₁ h₂
    | comment t =>
      simp only [List.cons_append, Gap.okAux, Bool.and_eq_true] at h₁ ⊢
      exact ⟨h₁.1, ih h₁.2 h₂⟩

theorem Gap.ok_append {b : Bool} {g₁ g₂ : Gap} (h₁ : Gap.ok false g₁ = true) (h₂ : Gap.ok b g₂ = true) :
    Gap.ok b (g₁ ++ g₂) = true :=
  Gap.okAux_append h₁ h₂

theorem comments_head_ws : ∀ {g : Gap} {acc : Ws} {t : Text} {w : Ws} {rest : List (Text × Ws)},
    (comments g acc).1 = (t, w) :: rest → acc ≠ .none → w ≠ .none
  | [], _, _, _, _, hc, _ => by simp [comments] at hc
  | .ws w' :: g, acc, t, w, rest, hc, hacc =>
    comments_head_ws (g := g) hc (Ws.max_ne_none_left hacc)
  | .comment t' :: g, acc, t, w, rest, hc, hacc => by
    simp only [comments, List.cons.injEq, Prod.mk.injEq] at hc
    exact hc.1.2 ▸ hacc

theorem comments_afterLine_ws {b : Bool} : ∀ {g : Gap} {acc : Ws} {t : Text} {w : Ws} {rest : List (Text × Ws)},
    Gap.okAux b true g = true → (comments g acc).1 = (t, w) :: rest → w ≠ .none
  | [], _, _, _, _, _, hc => by simp [comments] at hc
  | .ws .line :: g, acc, t, w, rest, _, hc =>
    comments_head_ws (g := g) hc (Ws.max_ne_none_right (by decide))
  | .ws .blank :: g, acc, t, w, rest, _, hc =>
    comments_head_ws (g := g) hc (Ws.max_ne_none_right (by decide))
  | .ws .none :: g, acc, t, w, rest, hg, hc =>
    comments_afterLine_ws (g := g) hg hc
  | .comment _ :: _, _, _, _, _, hg, _ => by simp [Gap.okAux] at hg

theorem comments_trailingOk {b : Bool} : ∀ {g : Gap} {al : Bool} {acc : Ws},
    Gap.okAux b al g = true → TrailingOk (comments g acc).1
  | [], _, _, _ => trivial
  | .ws .line :: g, _, _, hg => comments_trailingOk (g := g) hg
  | .ws .blank :: g, _, _, hg => comments_trailingOk (g := g) hg
  | .ws .none :: g, _, _, hg => comments_trailingOk (g := g) hg
  | .comment t :: g, al, acc, hg => by
    simp only [Gap.okAux, Bool.and_eq_true] at hg
    obtain ⟨⟨-, ht⟩, hg'⟩ := hg
    refine ⟨ht, ?_, comments_trailingOk (g := g) hg'⟩
    cases hc : (comments g .none).1 with
    | nil => trivial
    | cons p rest =>
      obtain ⟨t', w'⟩ := p
      cases w' with
      | line => trivial
      | blank => trivial
      | none =>
        cases hl : isLineComment t with
        | false => rfl
        | true =>
          rw [hl] at hg'
          exact absurd rfl (comments_afterLine_ws hg' hc)

theorem Gap.ok_trailing {b : Bool} {g : Gap} (hg : Gap.ok b g = true) (acc : Ws) :
    TrailingOk (comments g acc).1 :=
  comments_trailingOk hg

theorem Gap.ok_all_comments {b : Bool} {g : Gap} (hg : Gap.ok b g = true) (acc : Ws) :
    ∀ p ∈ (comments g acc).1, commentOk p.1 = true :=
  (Gap.ok_trailing hg acc).all_ok

/-! ## Continuation elimination for pretty -/

/-- Equation for `pretty` on `.args` when it is not `Tag({ … })`. -/
theorem pretty_args_nonrec (o : Options) (ind : Text) (used : Nat) (tag : String) (g : Gap)
    {xs : List Item} (hrec : ¬ ∃ g' fs after, xs = [.mk (.record g' fs) after]) (rest : Text) :
    pretty o ind used (.args tag g xs) rest =
      if Gap.quiet g && Item.quiet xs && flatList (Item.values xs) &&
          used + (line .spaced (.args tag g xs)).length ≤ o.width
      then line .spaced (.args tag g xs) ++ rest
      else
        let (cs, w) := comments g .none
        tag.toList ++
          if xs.isEmpty && cs.isEmpty then '(' :: ')' :: rest
          else '(' :: '\n' :: items o ⟨deeper o ind, [','], false, []⟩ true false cs w xs (ind ++ ')' :: rest) := by
  rcases xs with _ | ⟨⟨v, a⟩, _ | ⟨y, ys⟩⟩
  · rfl
  · cases v with
    | record g' fs => exact absurd ⟨g', fs, a, rfl⟩ hrec
    | _ => rfl
  · cases v <;> rfl
mutual
theorem pretty_append (o : Options) (ind : Text) (used : Nat) :
    ∀ (node : Node) (rest : Text), pretty o ind used node rest = pretty o ind used node [] ++ rest
  | .leaf s v, rest => by simp [pretty]
  | .bare t, rest => by simp [pretty]
  | .arr g xs, rest => by
    simp only [pretty]
    split
    · simp
    · split
      · simp
      · rw [items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ xs (ind ++ ']' :: rest),
            items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ xs (ind ++ [']'])]
        simp [List.append_assoc]
  | .record g fs, rest => by
    simp only [pretty]
    split
    · simp
    · rw [fields_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ fs (ind ++ '}' :: rest),
          fields_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ fs (ind ++ ['}'])]
      simp [List.append_assoc]
  | .braces t g fs, rest => by
    simp only [pretty]
    split
    · simp [List.append_assoc]
    · rw [fields_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ fs (ind ++ '}' :: rest),
          fields_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ fs (ind ++ ['}'])]
      simp [List.append_assoc]
  | .args t g xs, rest => by
    by_cases hrec : ∃ g' fs after, xs = [.mk (.record g' fs) after]
    · obtain ⟨g', fs, after, rfl⟩ := hrec
      simp only [pretty]
      split <;>
      · split
        · simp [List.append_assoc]
        · rw [fields_append o ⟨deeper o ind, [','], false, after⟩ true false _ _ fs (ind ++ '}' :: rest),
              fields_append o ⟨deeper o ind, [','], false, after⟩ true false _ _ fs (ind ++ ['}'])]
          simp [List.append_assoc]
    · rw [pretty_args_nonrec o ind used t g hrec rest, pretty_args_nonrec o ind used t g hrec []]
      split
      · simp
      · dsimp only
        split
        · simp [List.append_assoc]
        · rw [items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ xs (ind ++ ')' :: rest),
              items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ xs (ind ++ [')'])]
          simp [List.append_assoc]
termination_by node _ => sizeOf node

theorem items_append (o : Options) (r : Run) (first multi : Bool) (carry : List (Text × Ws)) (ws : Ws) :
    ∀ (xs : List Item) (rest : Text),
      items o r first multi carry ws xs rest = items o r first multi carry ws xs [] ++ rest
  | [], rest => by simp [items]
  | .mk v after :: xs, rest => by
    simp only [items]
    rw [pretty_append o r.ind _ v (_ ++ _ ++ '\n' :: items o r false _ _ _ xs rest),
        pretty_append o r.ind _ v (_ ++ _ ++ '\n' :: items o r false _ _ _ xs []),
        items_append o r false _ _ _ xs rest]
    simp [List.append_assoc]
termination_by xs _ => sizeOf xs

theorem fields_append (o : Options) (r : Run) (first multi : Bool) (carry : List (Text × Ws)) (ws : Ws) :
    ∀ (fs : List Field) (rest : Text),
      fields o r first multi carry ws fs rest = fields o r first multi carry ws fs [] ++ rest
  | [], rest => by simp [fields]
  | .mk k g₁ g₂ v after :: fs, rest => by
    simp only [fields]
    rw [pretty_append o r.ind _ v (_ ++ _ ++ '\n' :: fields o r false _ _ _ fs rest),
        pretty_append o r.ind _ v (_ ++ _ ++ '\n' :: fields o r false _ _ _ fs []),
        fields_append o r false _ _ _ fs rest]
    simp [List.append_assoc]
termination_by fs _ => sizeOf fs
end

/-! ## Pretty: leaves -/

/-- A checked string leaf fits `L.maxTextLength`. -/
theorem leafOk_str_length {s : Text} {x : String} (h : leafOk L s (.str x) = true) :
    x.length ≤ L.maxTextLength := by
  simp only [leafOk] at h
  split at h
  · rename_i t0
    obtain ⟨y, heq, hv⟩ := run_map_ok (readsAs_ok h)
    injection hv with hv; subst hv
    obtain ⟨_, _, hb⟩ := blockString_sound L t0 [] _ heq
    cases hb with
    | mk _ _ _ _ _ _ _ _ _ _ hl => exact hl
  · rename_i t0 _
    obtain ⟨y, heq, hv⟩ := run_map_ok (readsAs_ok h)
    injection hv with hv; subst hv
    obtain ⟨_, _, hb⟩ := basicString_sound L t0 [] _ heq
    cases hb with
    | mk _ s' _ hl => simpa using hl
  · simp at h

/-- **A leaf as `read` checked it is derived for its value in the pretty layout**, at any blank indent and depth. -/
theorem leafOk_pretty (o : Options) {ind : Text} (hind : Blank ind) {s : Text} {v : Value}
    (h : leafOk L s v = true) (n : Nat) : Val L n (leafPretty o ind s v) v := by
  cases v with
  | str x =>
    simp only [leafPretty]
    split
    · exact Pretty.blockString_val (deeper_blank o hind) (leafOk_str_length h) n
    · simpa [leafLine] using leafOk_val h n
  | num _ => simpa [leafPretty, leafLine] using leafOk_val h n
  | bytes _ => simpa [leafPretty, leafLine] using leafOk_val h n
  | arr _ => simp [leafOk] at h
  | record _ => simp [leafOk] at h
  | variant _ _ => simp [leafOk] at h

/-! ## Pretty: containers -/

/-- A node's pretty layout is derived at every blank indent and column budget. -/
def NodePrettyOk (L : Limits) (n : Nat) (o : Options) (node : Node) : Prop :=
  ∀ ind, Blank ind → ∀ used, Val L n (pretty o ind used node []) node.value

/-- A field's canonical key and its value's pretty layout. -/
def FieldPrettyNodeOk (L : Limits) (n : Nat) (o : Options) (f : Field) : Prop :=
  Key L (Canonical.key f.key) f.key ∧ NodePrettyOk L n o f.node

theorem Item.gapsOk_false_mem : ∀ {xs : List Item}, Item.gapsOk false xs = true →
    ∀ x ∈ xs, x.node.gapsOk = true
  | [], _, _, h => by simp at h
  | [.mk v g], h, x, hx => by
    simp only [Item.gapsOk, Bool.and_eq_true] at h
    simp only [List.mem_singleton] at hx; subst hx; exact h.1
  | .mk v g :: y :: ys, h, x, hx => by
    simp only [Item.gapsOk, Bool.and_eq_true] at h
    rcases List.mem_cons.mp hx with rfl | hx
    · exact h.1.1
    · exact Item.gapsOk_false_mem h.2 x hx

theorem Field.gapsOk_mem : ∀ {fs : List Field}, Field.gapsOk fs = true →
    ∀ f ∈ fs, f.node.gapsOk = true
  | [], _, _, h => by simp at h
  | .mk k g₁ g₂ v g :: fs, h, f, hf => by
    simp only [Field.gapsOk, Bool.and_eq_true] at h
    rcases List.mem_cons.mp hf with rfl | hf
    · exact h.1.1.2
    · exact Field.gapsOk_mem h.2 f hf

theorem items_pretty_cons (o : Options) {n : Nat} {ind ind' : Text} (hind : Blank ind) (hind' : Blank ind') :
    ∀ (x : Item) (xs : List Item) (first multi : Bool) (carry : List (Text × Ws)) (ws : Ws),
      Item.gapsOk false (x :: xs) = true →
      (∀ p ∈ carry, commentOk p.1 = true) →
      (∀ y ∈ x :: xs, NodePrettyOk L n o y.node) →
      ∃ lead rest,
        items o ⟨ind', [','], false, []⟩ first multi carry ws (x :: xs) ind = lead ++ rest ∧
        WS lead ∧ ItemsFrom L n rest (Item.values (x :: xs))
  | .mk v after, [], first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Item.gapsOk, Bool.and_eq_true] at hg
    have hv : Val L n (pretty o ind' (ind'.length + [','].length) v []) v.value :=
      hvals (.mk v after) (by simp) ind' hind' _
    have htr := trailing_ws (Gap.ok_trailing (by simpa using hg.2) .none)
    let start := commentLines ind' first multi carry ++
      blankLine (first && carry.isEmpty) (ws == .blank || (multi && carry.isEmpty))
    have hlead : WS (start ++ ind') :=
      ws_append (ws_append (commentLines_ws hind' first multi carry hcarry) (blankLine_ws _ _)) (ws_blanks hind')
    let cw := trailingText (trailing (comments (after ++ []) .none).1).1 ++
      '\n' :: (commentLines ind' false false (trailing (comments (after ++ []) .none).1).2 ++ ind)
    have hcw : WS cw := by
      have h1 : WS (trailingText (trailing (comments (after ++ []) .none).1).1 ++ ['\n']) := by
        simpa using htr.1
      have h2 : WS (commentLines ind' false false (trailing (comments (after ++ []) .none).1).2 ++ ind) :=
        ws_append (commentLines_ws hind' false false _ (by simpa using htr.2)) (ws_blanks hind)
      simpa [cw, List.append_assoc] using ws_append h1 h2
    refine ⟨start ++ ind', pretty o ind' (ind'.length + [','].length) v [] ++ ',' :: cw, ?_, hlead, ?_⟩
    · simp only [items, List.isEmpty_nil, ↓reduceIte, List.append_nil, start, cw]
      rw [pretty_append]
      simp [List.append_assoc]
    · simpa [Item.values, List.append_assoc] using ItemsFrom.lastComma n _ [] cw v.value hv .nil hcw
  | .mk v after, y :: ys, first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Item.gapsOk, Bool.and_eq_true] at hg
    have hv : Val L n (pretty o ind' (ind'.length + [','].length) v []) v.value :=
      hvals (.mk v after) (by simp) ind' hind' _
    have htr := trailing_ws (Gap.ok_trailing hg.1.2 .none)
    obtain ⟨lead', rest', heq', hlead', hrest'⟩ :=
      items_pretty_cons o hind hind' y ys false
        (false && (pretty o ind' (ind'.length + [','].length) v []).contains '\n')
        (trailing (comments after .none).1).2 (comments after .none).2
        hg.2 htr.2 (fun z hz => hvals z (by simp [hz]))
    let start := commentLines ind' first multi carry ++
      blankLine (first && carry.isEmpty) (ws == .blank || (multi && carry.isEmpty))
    have hlead : WS (start ++ ind') :=
      ws_append (ws_append (commentLines_ws hind' first multi carry hcarry) (blankLine_ws _ _)) (ws_blanks hind')
    let cw := trailingText (trailing (comments after .none).1).1 ++ '\n' :: lead'
    have hcw : WS cw := by
      simpa [cw, List.append_assoc] using ws_append htr.1 hlead'
    refine ⟨start ++ ind', pretty o ind' (ind'.length + [','].length) v [] ++ ',' :: cw ++ rest', ?_, hlead, ?_⟩
    · simp only [items, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, start, cw]
      rw [pretty_append, heq']
      simp [List.append_assoc]
    · simpa [Item.values, List.append_assoc] using ItemsFrom.cons n _ [] cw rest' v.value _ hv .nil hcw hrest'

theorem fields_pretty_cons (o : Options) {n : Nat} {ind ind' : Text} (hind : Blank ind) (hind' : Blank ind')
    {tail : Gap} (htail : Gap.ok false tail = true) :
    ∀ (f : Field) (fs : List Field) (first multi : Bool) (carry : List (Text × Ws)) (ws : Ws),
      Field.gapsOk (f :: fs) = true →
      (∀ p ∈ carry, commentOk p.1 = true) →
      (∀ g ∈ f :: fs, FieldPrettyNodeOk L n o g) →
      ∃ lead rest,
        fields o ⟨ind', [','], false, tail⟩ first multi carry ws (f :: fs) ind = lead ++ rest ∧
        WS lead ∧ FieldsFrom L n rest (Field.values (f :: fs))
  | .mk k g₁ g₂ v after, [], first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Field.gapsOk, Bool.and_eq_true] at hg
    obtain ⟨hk, hvok⟩ := hvals (.mk k g₁ g₂ v after) (by simp)
    let pre := Canonical.key k ++ [':', ' ']
    have hv : Val L n (pretty o ind' (ind'.length + pre.length + [','].length) v []) v.value :=
      hvok ind' hind' _
    have hmoved : ∀ p ∈ (comments (g₁ ++ g₂) ws).1, commentOk p.1 = true :=
      Gap.ok_all_comments (Gap.ok_append hg.1.1.1.1 hg.1.1.1.2) ws
    have hleadcs : ∀ p ∈ carry ++ (comments (g₁ ++ g₂) ws).1, commentOk p.1 = true := by
      intro p hp
      rcases List.mem_append.mp hp with hp | hp
      · exact hcarry p hp
      · exact hmoved p hp
    have htr := trailing_ws (Gap.ok_trailing (Gap.ok_append hg.1.2 htail) .none)
    let leadcs := carry ++ (comments (g₁ ++ g₂) ws).1
    let start := commentLines ind' first multi leadcs ++
      blankLine (first && leadcs.isEmpty) (((comments (g₁ ++ g₂) ws).1.isEmpty && ws == .blank) || (multi && leadcs.isEmpty))
    have hlead : WS (start ++ ind') :=
      ws_append (ws_append (commentLines_ws hind' first multi leadcs hleadcs) (blankLine_ws _ _)) (ws_blanks hind')
    let cw := trailingText (trailing (comments (after ++ tail) .none).1).1 ++
      '\n' :: (commentLines ind' false false (trailing (comments (after ++ tail) .none).1).2 ++ ind)
    have hcw : WS cw := by
      have h2 : WS (commentLines ind' false false (trailing (comments (after ++ tail) .none).1).2 ++ ind) :=
        ws_append (commentLines_ws hind' false false _ htr.2) (ws_blanks hind)
      simpa [cw, List.append_assoc] using ws_append htr.1 h2
    have hfield : Grammar.Field L n (pre ++ pretty o ind' (ind'.length + pre.length + [','].length) v []) (k, v.value) := by
      simpa [pre, List.append_assoc] using Grammar.Field.mk n _ [] [' '] _ k v.value hk .nil (ws_blanks (by decide)) hv
    refine ⟨start ++ ind', pre ++ pretty o ind' (ind'.length + pre.length + [','].length) v [] ++ ',' :: cw,
      ?_, hlead, ?_⟩
    · simp only [fields, List.isEmpty_nil, ↓reduceIte, start, leadcs, pre, cw]
      rw [pretty_append]
      simp [List.append_assoc]
    · simpa [Field.values, List.append_assoc] using FieldsFrom.lastComma n _ [] cw (k, v.value) hfield .nil hcw
  | .mk k g₁ g₂ v after, g :: gs, first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Field.gapsOk, Bool.and_eq_true] at hg
    obtain ⟨hk, hvok⟩ := hvals (.mk k g₁ g₂ v after) (by simp)
    let pre := Canonical.key k ++ [':', ' ']
    have hv : Val L n (pretty o ind' (ind'.length + pre.length + [','].length) v []) v.value :=
      hvok ind' hind' _
    have hmoved : ∀ p ∈ (comments (g₁ ++ g₂) ws).1, commentOk p.1 = true :=
      Gap.ok_all_comments (Gap.ok_append hg.1.1.1.1 hg.1.1.1.2) ws
    have hleadcs : ∀ p ∈ carry ++ (comments (g₁ ++ g₂) ws).1, commentOk p.1 = true := by
      intro p hp
      rcases List.mem_append.mp hp with hp | hp
      · exact hcarry p hp
      · exact hmoved p hp
    have htr := trailing_ws (Gap.ok_trailing hg.1.2 .none)
    obtain ⟨lead', rest', heq', hlead', hrest'⟩ :=
      fields_pretty_cons o hind hind' htail g gs false
        (false && (pretty o ind' (ind'.length + pre.length + [','].length) v []).contains '\n')
        (trailing (comments after .none).1).2 (comments after .none).2
        hg.2 htr.2 (fun z hz => hvals z (by simp [hz]))
    let leadcs := carry ++ (comments (g₁ ++ g₂) ws).1
    let start := commentLines ind' first multi leadcs ++
      blankLine (first && leadcs.isEmpty) (((comments (g₁ ++ g₂) ws).1.isEmpty && ws == .blank) || (multi && leadcs.isEmpty))
    have hlead : WS (start ++ ind') :=
      ws_append (ws_append (commentLines_ws hind' first multi leadcs hleadcs) (blankLine_ws _ _)) (ws_blanks hind')
    let cw := trailingText (trailing (comments after .none).1).1 ++ '\n' :: lead'
    have hcw : WS cw := by
      simpa [cw, List.append_assoc] using ws_append htr.1 hlead'
    have hfield : Grammar.Field L n (pre ++ pretty o ind' (ind'.length + pre.length + [','].length) v []) (k, v.value) := by
      simpa [pre, List.append_assoc] using Grammar.Field.mk n _ [] [' '] _ k v.value hk .nil (ws_blanks (by decide)) hv
    refine ⟨start ++ ind', pre ++ pretty o ind' (ind'.length + pre.length + [','].length) v [] ++ ',' :: cw ++ rest',
      ?_, hlead, ?_⟩
    · simp only [fields, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, start, leadcs, pre, cw]
      rw [pretty_append, heq']
      simp [List.append_assoc]
    · simpa [Field.values, List.append_assoc] using
        FieldsFrom.cons n _ [] cw rest' (k, v.value) _ hfield .nil hcw hrest'

theorem pretty_record_of_fields (o : Options) {m : Nat} {r : Text} {ind : Text} (hind : Blank ind)
    {head : Gap} {tail : Gap} (hhead : Gap.ok false head = true) (htail : Gap.ok false tail = true)
    (fs : List Field) (hgfs : Field.gapsOk fs = true)
    (ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → NodePrettyOk L n o f.node)
    (hr : Record L m r (Field.values fs)) :
    Record L m
      (let (cs, w) := comments head .none
       if fs.isEmpty && cs.isEmpty then ['{', '}']
       else '{' :: '\n' :: fields o ⟨deeper o ind, [','], false, tail⟩ true false cs w fs (ind ++ ['}']))
      (Field.values fs) := by
  cases hr with
  | mk _ inner _ hf hnd =>
    have hcs : ∀ p ∈ (comments head .none).1, commentOk p.1 = true := Gap.ok_all_comments hhead .none
    have hind' := deeper_blank o hind
    cases fs with
    | nil =>
      dsimp only
      split
      · simpa [Field.values] using Record.mk (L := L) m [] [] (Fields.empty m [] .nil) hnd
      · have hws : WS ('\n' :: (commentLines (deeper o ind) true false (comments head .none).1 ++ ind)) := by
          have := ws_append (commentLines_ws hind' true false _ hcs) (ws_blanks hind)
          simpa using ws_append ws_lf this
        simpa [fields, Field.values, List.append_assoc] using
          Record.mk (L := L) m _ [] (Fields.empty m _ hws) hnd
    | cons f fs' =>
      have hfp : ∀ g ∈ f :: fs', FieldPrettyNodeOk L m o g := by
        intro g hg
        have hmem : (g.key, g.node.value) ∈ Field.values (f :: fs') := by
          rw [Field.values_eq]; exact List.mem_map.mpr ⟨g, hg, rfl⟩
        obtain ⟨⟨k, hk⟩, ⟨s, hv⟩⟩ := hf.derived _ hmem
        exact ⟨key_canonical hk, ih g hg hv⟩
      obtain ⟨lead, rest, heq, hlead, hrest⟩ :=
        fields_pretty_cons o hind hind' htail f fs' true false (comments head .none).1 (comments head .none).2
          hgfs hcs hfp
      dsimp only
      simp only [List.isEmpty_cons, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
      rw [fields_append o ⟨deeper o ind, [','], false, tail⟩ true false _ _ (f :: fs') (ind ++ ['}']),
          ← List.append_assoc, ← fields_append o ⟨deeper o ind, [','], false, tail⟩ true false _ _ (f :: fs') ind,
          heq]
      have hfields : Fields L m (('\n' :: lead) ++ rest) (Field.values (f :: fs')) :=
        Fields.some m ('\n' :: lead) rest _ (by simpa using ws_append ws_lf hlead) hrest
      simpa [List.append_assoc] using Record.mk m _ _ hfields hnd

/-! ## Pretty: node induction -/

/-- **The pretty layout of a tree is derived for its value** wherever the value is (at the same depth),
    at every blank indent and column budget, with comments and spellings kept. -/
theorem Node.pretty_val (o : Options) :
    ∀ (node : Node), node.ok L = true → node.gapsOk = true →
      ∀ {n : Nat} {t : Text}, Val L n t node.value → NodePrettyOk L n o node
  | .leaf s v, hok, _, n, _, _, ind, hind, _ => by
    simpa [pretty, Node.value] using leafOk_pretty o hind hok n
  | .bare tag, _, _, n, t, hv, _, _, _ => by
    generalize hw : (Node.bare tag).value = w at hv
    cases hv with
    | tag _ t' ht hl =>
      simp only [Node.value, Value.variant.injEq] at hw
      obtain ⟨rfl, -⟩ := hw
      simpa [pretty, Node.value] using Val.tag n _ ht hl
    | payload _ _ _ _ _ _ _ _ _ hxs =>
      simp only [Node.value, Value.variant.injEq] at hw
      exact absurd hw.2.symm hxs
    | recordPayload => simp [Node.value] at hw
    | _ => simp [Node.value] at hw
  | .arr g xs, hok, hg, n, t, hv, ind, hind, used => by
    simp only [Node.gapsOk, Bool.and_eq_true] at hg
    have ih : ∀ x ∈ xs, ∀ {n : Nat} {t : Text}, Val L n t x.node.value → NodePrettyOk L n o x.node :=
      fun x hx _ _ h =>
        have : sizeOf x.node < sizeOf (Node.arr g xs) := by
          have := Item.sizeOf_node hx; simp only [Node.arr.sizeOf_spec]; omega
        Node.pretty_val o x.node (Item.ok_mem hok x hx) (Item.gapsOk_false_mem hg.2 x hx) h
    generalize hw : (Node.arr g xs).value = w at hv
    cases hv with
    | array m inner ys hi =>
      simp only [Node.value, Value.arr.injEq] at hw
      subst hw
      have hcs : ∀ p ∈ (comments g .none).1, commentOk p.1 = true := Gap.ok_all_comments hg.1 .none
      have hind' := deeper_blank o hind
      simp only [pretty]
      split
      · rename_i he
        have hxs : xs = [] := by
          cases xs with
          | nil => rfl
          | cons _ _ => simp at he
        subst hxs
        simpa [Item.values] using Val.array m [] [] (.empty m [] .nil)
      · split
        · simpa [Node.value] using
            Node.line_val .spaced Spacing.spaced_blank (.arr g xs) hok (Val.array m inner _ hi)
        · cases xs with
          | nil =>
            have hws : WS ('\n' :: (commentLines (deeper o ind) true false (comments g .none).1 ++ ind)) := by
              have := ws_append (commentLines_ws hind' true false _ hcs) (ws_blanks hind)
              simpa using ws_append ws_lf this
            simpa [items, Item.values, List.append_assoc] using
              Val.array m _ [] (Items.empty m _ hws)
          | cons x xs' =>
            have hvp : ∀ y ∈ x :: xs', NodePrettyOk L m o y.node := by
              intro y hy
              have hmem : y.node.value ∈ Item.values (x :: xs') := by
                rw [Item.values_eq]; exact List.mem_map.mpr ⟨y, hy, rfl⟩
              obtain ⟨s, hs⟩ := hi.vals _ hmem
              exact ih y hy hs
            obtain ⟨lead, rest, heq, hlead, hrest⟩ :=
              items_pretty_cons o hind hind' x xs' true false (comments g .none).1 (comments g .none).2
                hg.2 hcs hvp
            rw [items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ (x :: xs') (ind ++ [']']),
                ← List.append_assoc,
                ← items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ (x :: xs') ind,
                heq]
            have hitems : Items L m (('\n' :: lead) ++ rest) (Item.values (x :: xs')) :=
              Items.some m ('\n' :: lead) rest _ (by simpa using ws_append ws_lf hlead) hrest
            simpa [List.append_assoc] using Val.array m _ _ hitems
    | _ => simp [Node.value] at hw
  | .record g fs, hok, hg, n, t, hv, ind, hind, used => by
    simp only [Node.gapsOk, Bool.and_eq_true] at hg
    have ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → NodePrettyOk L n o f.node :=
      fun f hf _ _ h =>
        have : sizeOf f.node < sizeOf (Node.record g fs) := by
          have := Field.sizeOf_node hf; simp only [Node.record.sizeOf_spec]; omega
        Node.pretty_val o f.node (Field.ok_mem hok f hf) (Field.gapsOk_mem hg.2 f hf) h
    generalize hw : (Node.record g fs).value = w at hv
    cases hv with
    | record m r gs hr =>
      simp only [Node.value, Value.record.injEq] at hw
      subst hw
      have hrec := pretty_record_of_fields o hind hg.1 (by rfl : Gap.ok false [] = true) fs hg.2 ih hr
      simpa [pretty, Node.value] using Val.record m _ _ hrec
    | _ => simp [Node.value] at hw
  | .braces tag g fs, hok, hg, n, t, hv, ind, hind, used => by
    simp only [Node.gapsOk, Bool.and_eq_true] at hg
    have ih : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → NodePrettyOk L n o f.node :=
      fun f hf _ _ h =>
        have : sizeOf f.node < sizeOf (Node.braces tag g fs) := by
          have := Field.sizeOf_node hf; simp only [Node.braces.sizeOf_spec]; omega
        Node.pretty_val o f.node (Field.ok_mem hok f hf) (Field.gapsOk_mem hg.2 f hf) h
    generalize hw : (Node.braces tag g fs).value = w at hv
    cases hv with
    | payload m t' sp' inner xs ht hl _ hi _ =>
      simp only [Node.value, Value.variant.injEq] at hw
      obtain ⟨rfl, rfl⟩ := hw
      obtain ⟨s, hs⟩ := hi.vals (.record (Field.values fs)) (by simp)
      obtain ⟨k, rfl, hr⟩ := val_record' hs
      have hrec := pretty_record_of_fields o hind hg.1 (by rfl : Gap.ok false [] = true) fs hg.2 ih hr
      have := Val.recordPayload (k + 1) t' [' '] _ _ ht hl (by decide) (hrec.mono (k + 1) (by omega))
      simpa [pretty, Node.value] using this
    | recordPayload m t' sp' r gs ht hl _ hr =>
      simp only [Node.value, Value.variant.injEq, List.cons.injEq, Value.record.injEq, and_true] at hw
      obtain ⟨rfl, rfl⟩ := hw
      have hrec := pretty_record_of_fields o hind hg.1 (by rfl : Gap.ok false [] = true) fs hg.2 ih hr
      simpa [pretty, Node.value] using Val.recordPayload m t' [' '] _ _ ht hl (by decide) hrec
    | _ => simp [Node.value] at hw
  | .args tag g xs, hok, hg, n, t, hv, ind, hind, used => by
    have hok' : Item.ok L xs = true := by simp [Node.ok] at hok; exact hok.2
    have hne : xs ≠ [] := by simp [Node.ok] at hok; exact hok.1
    simp only [Node.gapsOk, Bool.and_eq_true] at hg
    have ih : ∀ x ∈ xs, ∀ {n : Nat} {t : Text}, Val L n t x.node.value → NodePrettyOk L n o x.node :=
      fun x hx _ _ h =>
        have : sizeOf x.node < sizeOf (Node.args tag g xs) := by
          have := Item.sizeOf_node hx; simp only [Node.args.sizeOf_spec]; omega
        Node.pretty_val o x.node (Item.ok_mem hok' x hx) (Item.gapsOk_false_mem hg.2 x hx) h
    generalize hw : (Node.args tag g xs).value = w at hv
    by_cases hrec : ∃ g' fs after, xs = [.mk (.record g' fs) after]
    · obtain ⟨g', fs, after, hxs⟩ := hrec
      have hokfs : Field.ok L fs = true := by subst hxs; simpa [Item.ok, Node.ok] using hok'
      have hgfs : Gap.ok false g' = true ∧ Field.gapsOk fs = true ∧ Gap.ok false after = true := by
        subst hxs; simp only [Item.gapsOk, Node.gapsOk, Bool.and_eq_true] at hg
        exact ⟨hg.2.1.1, hg.2.1.2, hg.2.2⟩
      have ihf : ∀ f ∈ fs, ∀ {n : Nat} {t : Text}, Val L n t f.node.value → NodePrettyOk L n o f.node :=
        fun f hf _ _ h =>
          have : sizeOf f.node < sizeOf (Node.args tag g xs) := by
            have := Field.sizeOf_node hf
            subst hxs
            simp only [Node.args.sizeOf_spec, List.cons.sizeOf_spec, List.nil.sizeOf_spec, Item.mk.sizeOf_spec,
              Node.record.sizeOf_spec]
            omega
          Node.pretty_val o f.node (Field.ok_mem hokfs f hf) (Field.gapsOk_mem hgfs.2.1 f hf) h
      have hhead : Gap.ok false (g ++ g' ++ (if fs.isEmpty then after else [])) = true := by
        have h1 := Gap.ok_append hg.1 hgfs.1
        split
        · exact Gap.ok_append h1 hgfs.2.2
        · simpa using h1
      subst hxs
      cases hv with
      | payload m t' sp' inner ys ht hl _ hi _ =>
        simp only [Node.value, Item.values, Value.variant.injEq] at hw
        obtain ⟨rfl, rfl⟩ := hw
        obtain ⟨s, hs⟩ := hi.vals (.record (Field.values fs)) (by simp)
        obtain ⟨k, rfl, hr⟩ := val_record' hs
        have hbuilt := pretty_record_of_fields o hind hhead hgfs.2.2 fs hgfs.2.1 ihf hr
        have := Val.recordPayload (k + 1) t' [' '] _ _ ht hl (by decide) (hbuilt.mono (k + 1) (by omega))
        simpa [pretty, Node.value, Item.values] using this
      | recordPayload m t' sp' r gs ht hl _ hr =>
        simp only [Node.value, Item.values, Value.variant.injEq, List.cons.injEq, Value.record.injEq, and_true] at hw
        obtain ⟨rfl, rfl⟩ := hw
        have hbuilt := pretty_record_of_fields o hind hhead hgfs.2.2 fs hgfs.2.1 ihf hr
        simpa [pretty, Node.value, Item.values] using Val.recordPayload m t' [' '] _ _ ht hl (by decide) hbuilt
      | _ => simp [Node.value, Item.values] at hw
    · have hpretty := pretty_args_nonrec o ind used tag g hrec []
      cases hv with
      | payload m t' sp' inner ys ht hl hsp hi hys =>
        simp only [Node.value, Value.variant.injEq] at hw
        obtain ⟨rfl, rfl⟩ := hw
        rw [hpretty]
        split
        · simpa [Node.value] using
            Node.line_val .spaced Spacing.spaced_blank (.args (String.ofList t') g xs) hok
              (Val.payload m t' sp' inner _ ht hl hsp hi hys)
        · rcases xs with _ | ⟨x, xs'⟩
          · exact absurd rfl hne
          · have hcs : ∀ p ∈ (comments g .none).1, commentOk p.1 = true := Gap.ok_all_comments hg.1 .none
            have hind' := deeper_blank o hind
            have hvp : ∀ y ∈ x :: xs', NodePrettyOk L m o y.node := by
              intro y hy
              have hmem : y.node.value ∈ Item.values (x :: xs') := by
                rw [Item.values_eq]; exact List.mem_map.mpr ⟨y, hy, rfl⟩
              obtain ⟨s, hs⟩ := hi.vals _ hmem
              exact ih y hy hs
            obtain ⟨lead, rest, heq, hlead, hrest⟩ :=
              items_pretty_cons o hind hind' x xs' true false (comments g .none).1 (comments g .none).2
                hg.2 hcs hvp
            dsimp only
            simp only [List.isEmpty_cons, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
            rw [items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ (x :: xs') (ind ++ [')']),
                ← List.append_assoc,
                ← items_append o ⟨deeper o ind, [','], false, []⟩ true false _ _ (x :: xs') ind,
                heq]
            have hitems : Items L m (('\n' :: lead) ++ rest) (Item.values (x :: xs')) :=
              Items.some m ('\n' :: lead) rest _ (by simpa using ws_append ws_lf hlead) hrest
            simpa [Node.value, List.append_assoc] using Val.payload m t' [] _ _ ht hl (by simp) hitems hys
      | recordPayload m t' sp' r gs ht hl _ hr =>
        simp only [Node.value, Value.variant.injEq] at hw
        obtain ⟨-, hvs⟩ := hw
        rcases xs with _ | ⟨⟨v, a⟩, _ | ⟨⟨w, b⟩, ys⟩⟩
        · simp [Item.values] at hvs
        · simp only [Item.values, List.cons.injEq, and_true] at hvs
          cases v with
          | record g' fs => exact absurd ⟨g', fs, a, rfl⟩ hrec
          | leaf s w =>
            simp only [Node.value] at hvs
            subst hvs
            simp [Item.ok, Node.ok, leafOk] at hok'
          | _ => simp [Node.value] at hvs
        · simp [Item.values] at hvs
      | tag _ _ _ _ =>
        simp only [Node.value, Value.variant.injEq] at hw
        rcases xs with _ | ⟨⟨v, a⟩, ys⟩
        · exact absurd rfl hne
        · simp [Item.values] at hw
      | _ => simp [Node.value] at hw
termination_by node => sizeOf node
decreasing_by
  all_goals
    simp only [Node.arr.sizeOf_spec, Node.record.sizeOf_spec, Node.braces.sizeOf_spec, Node.args.sizeOf_spec] at *
    omega

/-! ## Pretty: files -/

theorem Item.gapsOk_true_mem : ∀ {xs : List Item}, Item.gapsOk true xs = true →
    ∀ x ∈ xs, x.node.gapsOk = true
  | [], _, _, h => by simp at h
  | [.mk v g], h, x, hx => by
    simp only [Item.gapsOk, Bool.and_eq_true] at h
    simp only [List.mem_singleton] at hx; subst hx; exact h.1
  | .mk v g :: y :: ys, h, x, hx => by
    simp only [Item.gapsOk, Bool.and_eq_true] at h
    rcases List.mem_cons.mp hx with rfl | hx
    · exact h.1.1
    · exact Item.gapsOk_true_mem h.2 x hx

theorem fileItems_pretty_stream (o : Options) :
    ∀ (x : Item) (xs : List Item) (first multi : Bool) (carry : List (Text × Ws)) (ws : Ws),
      Item.gapsOk true (x :: xs) = true →
      (∀ p ∈ carry, commentOk p.1 = true) →
      (∀ y ∈ x :: xs, NodePrettyOk L L.maxDepth o y.node) →
      ∃ lead rest,
        items o ⟨[], [','], true, []⟩ first multi carry ws (x :: xs) [] = lead ++ rest ∧
        WS lead ∧ FileItems L rest (Item.values (x :: xs))
  | .mk v after, [], first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Item.gapsOk, Bool.and_eq_true] at hg
    have hv : Val L L.maxDepth (pretty o [] (([] : Text).length + [','].length) v []) v.value :=
      hvals (.mk v after) (by simp) [] blank_nil' _
    have htr := trailing_ws (Gap.ok_trailing (by simpa using hg.2) .none)
    let start := commentLines [] first multi carry ++
      blankLine (first && carry.isEmpty) (ws == .blank || (multi && carry.isEmpty))
    have hlead : WS start :=
      ws_append (commentLines_ws blank_nil' first multi carry hcarry) (blankLine_ws _ _)
    let cw := trailingText (trailing (comments (after ++ []) .none).1).1 ++
      '\n' :: commentLines [] false false (trailing (comments (after ++ []) .none).1).2
    have hcw : WS cw := by
      have h1 : WS (trailingText (trailing (comments (after ++ []) .none).1).1 ++ ['\n']) := by
        simpa using htr.1
      have h2 : WS (commentLines [] false false (trailing (comments (after ++ []) .none).1).2) :=
        commentLines_ws blank_nil' false false _ (by simpa using htr.2)
      simpa [cw, List.append_assoc] using ws_append h1 h2
    refine ⟨start, pretty o [] (([] : Text).length + [','].length) v [] ++ ',' :: cw, ?_, hlead, ?_⟩
    · simp only [items, List.isEmpty_nil, ↓reduceIte, List.append_nil, start, cw]
      rw [pretty_append]
      simp [List.append_assoc]
    · simpa [Item.values, List.append_assoc] using
        FileItems.lastComma _ [] cw v.value hv .nil (.ws cw hcw)
  | .mk v after, y :: ys, first, multi, carry, ws, hg, hcarry, hvals => by
    simp only [Item.gapsOk, Bool.and_eq_true] at hg
    have hv : Val L L.maxDepth (pretty o [] (([] : Text).length + [','].length) v []) v.value :=
      hvals (.mk v after) (by simp) [] blank_nil' _
    have htr := trailing_ws (Gap.ok_trailing hg.1.2 .none)
    obtain ⟨lead', rest', heq', hlead', hrest'⟩ :=
      fileItems_pretty_stream o y ys false
        (true && (pretty o [] (([] : Text).length + [','].length) v []).contains '\n')
        (trailing (comments after .none).1).2 (comments after .none).2
        hg.2 htr.2 (fun z hz => hvals z (by simp [hz]))
    let start := commentLines [] first multi carry ++
      blankLine (first && carry.isEmpty) (ws == .blank || (multi && carry.isEmpty))
    have hlead : WS start :=
      ws_append (commentLines_ws blank_nil' first multi carry hcarry) (blankLine_ws _ _)
    let cw := trailingText (trailing (comments after .none).1).1 ++ '\n' :: lead'
    have hcw : WS cw := by
      simpa [cw, List.append_assoc] using ws_append htr.1 hlead'
    refine ⟨start, pretty o [] (([] : Text).length + [','].length) v [] ++ ',' :: cw ++ rest', ?_, hlead, ?_⟩
    · simp only [items, List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, start, cw]
      rw [pretty_append, heq']
      simp [List.append_assoc]
    · simpa [Item.values, List.append_assoc] using
        FileItems.cons _ [] cw rest' v.value _ hv .nil hcw hrest'

theorem file_pretty (o : Options) {f : File} (hg : f.gapsOk = true)
    (hvals : ∀ y ∈ f.items, NodePrettyOk L L.maxDepth o y.node) :
    Grammar.File L (prettyFile o f) f.values := by
  obtain ⟨first, xs⟩ := f
  simp only [File.gapsOk, Bool.and_eq_true] at hg
  have hcs : ∀ p ∈ (comments first .none).1, commentOk p.1 = true := Gap.ok_all_comments hg.1 .none
  cases xs with
  | nil =>
    have hws : WS (commentLines [] true false (comments first .none).1) :=
      commentLines_ws blank_nil' true false _ hcs
    simpa [prettyFile, items, File.values, Item.values] using
      Grammar.File.empty (L := L) [] _ (.inl rfl) (.ws _ hws)
  | cons x xs' =>
    cases xs' with
    | nil =>
      by_cases hst : o.stream = true
      · obtain ⟨lead, rest, heq, hlead, hrest⟩ :=
          fileItems_pretty_stream o x [] true false (comments first .none).1 (comments first .none).2
            hg.2 hcs hvals
        have hpf : prettyFile o ⟨first, [x]⟩ = lead ++ rest := by
          simpa [prettyFile, hst] using heq
        rw [hpf]
        simpa [File.values] using Grammar.File.values [] lead rest _ (.inl rfl) hlead hrest
      · obtain ⟨v, after⟩ := x
        simp only [Item.gapsOk, Bool.and_eq_true] at hg
        have hv : Val L L.maxDepth (pretty o [] 0 v []) v.value :=
          hvals (.mk v after) (by simp) [] blank_nil' 0
        have htr := trailing_ws (Gap.ok_trailing (by simpa using hg.2.2) .none)
        let start := commentLines [] true false (comments first .none).1 ++
          blankLine (true && (comments first .none).1.isEmpty) ((comments first .none).2 == .blank || (false && (comments first .none).1.isEmpty))
        have hlead : WS start :=
          ws_append (commentLines_ws blank_nil' true false _ hcs) (blankLine_ws _ _)
        let cw := trailingText (trailing (comments (after ++ []) .none).1).1 ++
          '\n' :: commentLines [] false false (trailing (comments (after ++ []) .none).1).2
        have hcw : WS cw := by
          have h1 : WS (trailingText (trailing (comments (after ++ []) .none).1).1 ++ ['\n']) := by
            simpa using htr.1
          have h2 : WS (commentLines [] false false (trailing (comments (after ++ []) .none).1).2) :=
            commentLines_ws blank_nil' false false _ (by simpa using htr.2)
          simpa [cw, List.append_assoc] using ws_append h1 h2
        have hpf : prettyFile o ⟨first, [.mk v after]⟩ = start ++ (pretty o [] 0 v [] ++ cw) := by
          simp only [prettyFile, hst, List.length_singleton, Nat.lt_irrefl, decide_false, Bool.or_self,
            Bool.false_eq_true, ↓reduceIte, items, List.isEmpty_nil, List.append_nil, List.nil_append,
            List.length_nil, Nat.add_zero, start, cw]
          rw [pretty_append]
        rw [hpf]
        simpa [File.values, Item.values] using
          Grammar.File.values [] start _ _ (.inl rfl) hlead (FileItems.last _ cw v.value hv (.ws cw hcw))
    | cons y ys =>
      obtain ⟨lead, rest, heq, hlead, hrest⟩ :=
        fileItems_pretty_stream o x (y :: ys) true false (comments first .none).1 (comments first .none).2
          hg.2 hcs hvals
      have hgt : (x :: y :: ys).length > 1 := by simp
      have hpf : prettyFile o ⟨first, x :: y :: ys⟩ = lead ++ rest := by
        simpa [prettyFile, hgt] using heq
      rw [hpf]
      simpa [File.values] using Grammar.File.values [] lead rest _ (.inl rfl) hlead hrest

/-- **A document written in the pretty layout parses to the values it was read with.** -/
theorem parse_prettyFile (o : Options) {input : Text} {f : File}
    (h : read L input = .ok f) : Parser.parse L (prettyFile o f) = Parser.parse L input := by
  obtain ⟨hp, hok, hg⟩ := read_ok h
  rw [hp]
  have hvals := File.vals ((parse_correct L input f.values).mp hp)
  have hitemsGaps : Item.gapsOk true f.items = true := (Bool.and_eq_true _ _).mp hg |>.2
  refine (parse_correct L _ _).mpr (file_pretty o hg fun y hy => ?_)
  have hmem : y.node.value ∈ f.values := by
    simp only [File.values, Item.values_eq]; exact List.mem_map.mpr ⟨y, hy, rfl⟩
  obtain ⟨s, hs⟩ := hvals _ hmem
  exact Node.pretty_val o y.node (Item.ok_mem hok y hy) (Item.gapsOk_true_mem hitemsGaps y hy) hs

/--
**Pretty keeps the values** (§11): when the formatter writes a text in the
pretty layout (keeping comments, blank lines, spellings, block strings, and
inline scalar arrays / positional payloads), it parses to the values of the
input, in the same order.
-/
theorem parse_format_pretty {o : Options} {input out : Text} (h : format L .pretty o input = .ok out) :
    Parser.parse L out = Parser.parse L input := by
  unfold format at h
  cases hr : read L input with
  | error e => rw [hr] at h; cases h
  | ok f =>
    rw [hr] at h
    obtain ⟨rfl, _⟩ := Layout.fitText_ok h
    simp only [File.format]
    exact parse_prettyFile o hr

/-- **What the formatter writes can be read back** within the same text limit (§7, §11), unless it was told that the file is a stream. -/
theorem parseText_format_pretty {o : Options} {input out : Text} {vs : List Value} (ho : o.stream = false)
    (hi : Parser.parseText L input = .ok vs) (h : format L .pretty o input = .ok out) : Parser.parseText L out = .ok vs := by
  have h1 := parse_format_pretty h
  have h2 : Parser.countedLength out ≤ L.maxTextLength := by
    unfold format at h
    cases hr : read L input with
    | error e => rw [hr] at h; cases h
    | ok f => rw [hr] at h; exact (Layout.fitText_ok h).2 ho
  unfold Parser.parseText at hi ⊢
  rw [ite_eq_right (by omega), h1]
  split at hi
  · cases hi
  · exact hi

end Haus.Format
