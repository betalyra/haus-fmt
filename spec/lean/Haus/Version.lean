import Haus.Canonical
import Haus.RoundTrip.Values
import Haus.Schema.Decode
import Haus.Json.SchemaBased
import Haus.Stream.Limited
import Haus.Layout.Compact

/-!
# Versions (spec §10)

From 1.0 on, haus only grows: a later version may make invalid text valid,
but never makes valid text invalid, never changes what valid text means,
what an existing schema accepts or decodes to, or the canonical form or
hash of a value. Default limits may only grow (§7). The three JSON mappings
never change (§16), and neither do the compact and minimised layouts (§11;
the pretty layout may change, as only people read it). Error codes are never renamed or removed, and an input
with one mistake gets the same code everywhere (§17). `Extends old new`
states all of that for two versions, each given by what it fixes.

Defined here, with reflexivity and transitivity; each release proves
`Extends previous release` when it is made. Design review C5 added the JSON
mappings, the hash, the default limits and the error codes.
-/

namespace Haus
open Schema

/--
Reading text: what is read, or the code of the error (§17, by its name, so
that versions with different catalogues compare).
-/
abbrev Reads (α : Type) := Text → Except String α

/--
A type of a version (built in, or of a schema), each part written on haus
values and texts, so that versions with different host types compare.
-/
structure TypeV where
  /-- Decoding (§15), written as the value its encoder writes for what it decoded (`none`: not accepted). -/
  decode : Value → Option Value
  /-- Its schema-based JSON (§16.3): the text written for a value the type decodes (`none`: not decoded, or no form). -/
  toJson : Value → Option Text
  /-- Reading its schema-based JSON (§16.3): the value the decoded result encodes to. -/
  fromJson : Reads Value

/-- What a version of haus fixes. -/
structure Version where
  /-- Its default limits (§7). -/
  limits : Limits
  /-- Its default value limit of stream readers (§7). -/
  maxValueLength : Nat
  /-- Its catalogue of error codes (§17). -/
  codes : List String
  /-- Its files (§1–§8): the values of a text, or the code of the error. -/
  parse : Reads (List Value)
  /--
  The code it fixes for a text with one mistake (§17: the same in every
  implementation; the conformance suite's error cases); `none` for a valid
  text, or one whose code is not fixed (several mistakes, §8).
  -/
  fixed : Text → Option String
  /-- Its canonical form (§12). -/
  canonical : Value → Text
  /-- What `hashAll` hashes for a list of values (§12); `hash v` is `hashAll [v]`. SHA-256 itself is outside the model. -/
  hashAll : List Value → Text
  /-- Its built-in types (§13.1, §13.2), by name. -/
  builtin : String → Option TypeV
  /-- Its schema files (§14, §15): a schema's types, by name; `none` when the schema is rejected. -/
  schema : Text → Option (String → Option TypeV)
  /-- Self-describing JSON (§16.2): the text written for a value. -/
  writeHausJson : Value → Text
  /-- Reading self-describing JSON (§16.2). -/
  readHausJson : Reads Value
  /-- The JSON import (§16.1). -/
  readImport : Reads Value
  /-- The compact layout (§11): the text written for a file's values. -/
  compactAll : List Value → Text
  /-- The minimised layout (§11): the text written for a file's values. -/
  minimisedAll : List Value → Text

/-- What `hash` hashes for one value (§12). -/
def Version.hash (V : Version) (v : Value) : Text := V.hashAll [v]

/-- The values a version can write: those its files hold. -/
def Version.Expresses (V : Version) (v : Value) : Prop := ∃ t vs, V.parse t = .ok vs ∧ v ∈ vs

/-- A version reports the codes it fixes (`haus-ref --suite` checks this on the suite's error cases). -/
def Version.Conforms (V : Version) : Prop := ∀ t c, V.fixed t = some c → V.parse t = .error c

/-- `r'` reads everything `r` reads, as `r` does (and may read more). -/
def Keeps {α : Type} (r r' : Reads α) : Prop := ∀ t a, r t = .ok a → r' t = .ok a

/-- Default limits that are at least as large (§7: they may only grow). -/
def Limits.Le (L L' : Limits) : Prop :=
  L.maxDepth ≤ L'.maxDepth ∧ L.maxNumberLength ≤ L'.maxNumberLength ∧
  L.maxExponent ≤ L'.maxExponent ∧ L.maxStringLength ≤ L'.maxStringLength ∧
  L.maxNodes ≤ L'.maxNodes

/-- Two types decode alike and have the same schema-based JSON on what `V` can express, and the new one reads all JSON the old one reads. -/
def Version.SameType (V : Version) (T T' : TypeV) : Prop :=
  (∀ v, V.Expresses v → T'.decode v = T.decode v) ∧
  (∀ v, V.Expresses v → T'.toJson v = T.toJson v) ∧
  Keeps T.fromJson T'.fromJson

/-- Two schemas have the same types, alike on what `V` can express. -/
def Version.SameTypes (V : Version) (types types' : String → Option TypeV) : Prop :=
  ∀ name T, types name = some T → ∃ T', types' name = some T' ∧ V.SameType T T'

/--
**`new` extends `old`** (§10, §7, §12, §16, §17): every text `old` accepts,
`new` accepts with the same values; on what `old` can express, the
canonical form, the hash and the self-describing JSON are the same; every
built-in type and every type of a schema `old` accepts decodes alike and
has the same schema-based JSON there; each JSON reader reads what the old
one reads, alike; the default limits only grow; no code leaves the
catalogue; a text with one mistake keeps its code, unless it has
become valid; and the compact and minimised layouts write what `old` can
express as `old` does (§10).
-/
structure Extends (old new : Version) : Prop where
  parse : Keeps old.parse new.parse
  canonical : ∀ v, old.Expresses v → new.canonical v = old.canonical v
  hashAll : ∀ vs, (∀ v ∈ vs, old.Expresses v) → new.hashAll vs = old.hashAll vs
  builtin : ∀ name T, old.builtin name = some T → ∃ T', new.builtin name = some T' ∧ old.SameType T T'
  schema : ∀ s types, old.schema s = some types → ∃ types', new.schema s = some types' ∧ old.SameTypes types types'
  writeHausJson : ∀ v, old.Expresses v → new.writeHausJson v = old.writeHausJson v
  readHausJson : Keeps old.readHausJson new.readHausJson
  readImport : Keeps old.readImport new.readImport
  limits : Limits.Le old.limits new.limits
  maxValueLength : old.maxValueLength ≤ new.maxValueLength
  codes : old.codes ⊆ new.codes
  fixed : ∀ t c, old.fixed t = some c → new.fixed t = some c ∨ ∃ vs, new.parse t = .ok vs
  compactAll : ∀ vs, (∀ v ∈ vs, old.Expresses v) → new.compactAll vs = old.compactAll vs
  minimisedAll : ∀ vs, (∀ v ∈ vs, old.Expresses v) → new.minimisedAll vs = old.minimisedAll vs

namespace Keeps

theorem refl {α : Type} (r : Reads α) : Keeps r r := fun _ _ h => h

theorem trans {α : Type} {r r' r'' : Reads α} (h : Keeps r r') (h' : Keeps r' r'') : Keeps r r'' :=
  fun t a hr => h' t a (h t a hr)

end Keeps

theorem Limits.Le.refl (L : Limits) : Limits.Le L L :=
  ⟨Nat.le_refl _, Nat.le_refl _, Nat.le_refl _, Nat.le_refl _, Nat.le_refl _⟩

theorem Limits.Le.trans {a b c : Limits} (h : Limits.Le a b) (h' : Limits.Le b c) : Limits.Le a c :=
  ⟨Nat.le_trans h.1 h'.1, Nat.le_trans h.2.1 h'.2.1, Nat.le_trans h.2.2.1 h'.2.2.1,
   Nat.le_trans h.2.2.2.1 h'.2.2.2.1, Nat.le_trans h.2.2.2.2 h'.2.2.2.2⟩

/-- Widening `maxNumberLength` widens the derived `maxHexDigits` limit (§7). -/
theorem Limits.Le.maxHexDigits {L L' : Limits} (h : Limits.Le L L') :
    L.maxHexDigits ≤ L'.maxHexDigits := by
  rw [Limits.maxHexDigits_iff]
  have h1 := (Limits.maxHexDigits_iff L L.maxHexDigits).mp (Nat.le_refl _)
  exact Nat.le_trans h1 (Nat.pow_le_pow_right (by decide) (Nat.sub_le_sub_right h.2.1 1))

/-! ## Limits monotonicity (spec §7, §10) -/

/-- Widening limits preserves `NumberLit`. -/
theorem Grammar.NumberLit.monoLimits {L L' : Limits} {t : Text}
    (hn : Grammar.NumberLit L t) (h : Limits.Le L L') : Grammar.NumberLit L' t := by
  cases hn with
  | decimal s i f e hs hi hf he hexp hlen =>
    exact .decimal s i f e hs hi hf he (Nat.le_trans hexp h.2.2.1) (Nat.le_trans hlen h.2.1)
  | hex s ds hs hd hlen hhex =>
    exact .hex s ds hs hd (Nat.le_trans hlen h.2.1) (Nat.le_trans hhex h.maxHexDigits)
  | binary s ds hs hd hlen =>
    exact .binary s ds hs hd (Nat.le_trans hlen h.2.1)

/-- Widening limits preserves `BasicString`. -/
theorem Grammar.BasicString.monoLimits {L L' : Limits} {t : Text} {s : String}
    (hb : Grammar.BasicString L t s) (h : Limits.Le L L') : Grammar.BasicString L' t s := by
  cases hb with
  | mk raw s' hc hl => exact .mk raw s' hc (Nat.le_trans hl h.2.2.2.1)

/-- Widening limits preserves `BlockString`. -/
theorem Grammar.BlockString.monoLimits {L L' : Limits} {t : Text} {s : String}
    (hb : Grammar.BlockString L t s) (h : Limits.Le L L') : Grammar.BlockString L' t s := by
  cases hb with
  | mk sp nl content indent ss hsp hnl hind hbl hnq hl =>
    exact .mk sp nl content indent ss hsp hnl hind hbl hnq (Nat.le_trans hl h.2.2.2.1)

/-- Widening limits preserves `Key`. -/
theorem Grammar.Key.monoLimits {L L' : Limits} :
    ∀ {t : Text} {s : String}, Grammar.Key L t s → Limits.Le L L' → Grammar.Key L' t s
  | _, _, .ident t hi hl, h => .ident t hi (Nat.le_trans hl h.2.2.2.1)
  | _, _, .quoted t s hb, h => .quoted t s (hb.monoLimits h)

mutual
/-- Widening limits preserves `Grammar.Val` at the same depth budget. -/
theorem Grammar.Val.monoLimits {L L' : Limits} {n : Nat} {t : Text} {v : Value} :
    Grammar.Val L n t v → Limits.Le L L' → Grammar.Val L' n t v
  | .number n t hn, h => .number n t (hn.monoLimits h)
  | .string n t s hs, h => .string n t s (hs.monoLimits h)
  | .blockString n t s hs, h => .blockString n t s (hs.monoLimits h)
  | .bytes n raw bs hb hl, h => .bytes n raw bs hb (Nat.le_trans hl h.2.2.2.1)
  | .array n inner xs hi, h => .array n inner xs (hi.monoLimits h)
  | .record n t fs hr, h => .record n t fs (hr.monoLimits h)
  | .tag n t ht hl, h => .tag n t ht (Nat.le_trans hl h.2.2.2.1)
  | .payload n t sp inner xs ht hl hsp hi hne, h =>
    .payload n t sp inner xs ht (Nat.le_trans hl h.2.2.2.1) hsp (hi.monoLimits h) hne
  | .recordPayload n t sp r fs ht hl hsp hr, h =>
    .recordPayload n t sp r fs ht (Nat.le_trans hl h.2.2.2.1) hsp (hr.monoLimits h)

/-- Widening limits preserves `Grammar.Items`. -/
theorem Grammar.Items.monoLimits {L L' : Limits} {n : Nat} {t : Text} {xs : List Value} :
    Grammar.Items L n t xs → Limits.Le L L' → Grammar.Items L' n t xs
  | .empty n w hw, _ => .empty n w hw
  | .some n w t xs hw hi, h => .some n w t xs hw (hi.monoLimits h)

/-- Widening limits preserves `Grammar.ItemsFrom`. -/
theorem Grammar.ItemsFrom.monoLimits {L L' : Limits} {n : Nat} {t : Text} {xs : List Value} :
    Grammar.ItemsFrom L n t xs → Limits.Le L L' → Grammar.ItemsFrom L' n t xs
  | .last n v w x hv hw, h => .last n v w x (hv.monoLimits h) hw
  | .lastComma n v w w' x hv hw hw', h => .lastComma n v w w' x (hv.monoLimits h) hw hw'
  | .cons n v w w' t x xs hv hw hw' hi, h => .cons n v w w' t x xs (hv.monoLimits h) hw hw' (hi.monoLimits h)

/-- Widening limits preserves `Grammar.Record`. -/
theorem Grammar.Record.monoLimits {L L' : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} :
    Grammar.Record L n t fs → Limits.Le L L' → Grammar.Record L' n t fs
  | .mk n inner fs hf hnd, h => .mk n inner fs (hf.monoLimits h) hnd

/-- Widening limits preserves `Grammar.Fields`. -/
theorem Grammar.Fields.monoLimits {L L' : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} :
    Grammar.Fields L n t fs → Limits.Le L L' → Grammar.Fields L' n t fs
  | .empty n w hw, _ => .empty n w hw
  | .some n w t fs hw hf, h => .some n w t fs hw (hf.monoLimits h)

/-- Widening limits preserves `Grammar.FieldsFrom`. -/
theorem Grammar.FieldsFrom.monoLimits {L L' : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} :
    Grammar.FieldsFrom L n t fs → Limits.Le L L' → Grammar.FieldsFrom L' n t fs
  | .last n f w x hf hw, h => .last n f w x (hf.monoLimits h) hw
  | .lastComma n f w w' x hf hw hw', h => .lastComma n f w w' x (hf.monoLimits h) hw hw'
  | .cons n f w w' t x xs hf hw hw' hi, h => .cons n f w w' t x xs (hf.monoLimits h) hw hw' (hi.monoLimits h)

/-- Widening limits preserves `Grammar.Field`. -/
theorem Grammar.Field.monoLimits {L L' : Limits} {n : Nat} {t : Text} {f : String × Value} :
    Grammar.Field L n t f → Limits.Le L L' → Grammar.Field L' n t f
  | .mk n k w w' v key x hk hw hw' hv, h => .mk n k w w' v key x (hk.monoLimits h) hw hw' (hv.monoLimits h)
end

/-- Widening limits preserves `Grammar.FileItems` (both value limits and `maxDepth`). -/
theorem Grammar.FileItems.monoLimits {L L' : Limits} {t : Text} {vs : List Value}
    (hf : Grammar.FileItems L t vs) (h : Limits.Le L L') : Grammar.FileItems L' t vs := by
  induction hf with
  | last v w x hv hw => exact .last v w x ((hv.monoLimits h).mono L'.maxDepth h.1) hw
  | lastComma v w w' x hv hw hw' => exact .lastComma v w w' x ((hv.monoLimits h).mono L'.maxDepth h.1) hw hw'
  | cons v w w' t x xs hv hw hw' _ ih =>
    exact .cons v w w' t x xs ((hv.monoLimits h).mono L'.maxDepth h.1) hw hw' ih

/-- Widening limits preserves `Grammar.File`: every file accepted under `L` is accepted under `L'` with the same values. -/
theorem Grammar.File.monoLimits {L L' : Limits} {t : Text} {vs : List Value} :
    Grammar.File L t vs → Limits.Le L L' → Grammar.File L' t vs
  | .empty b w hb hw, _ => .empty b w hb hw
  | .values b w t xs hb hw hi, h => .values b w t xs hb hw (hi.monoLimits h)

/--
**Widening limits preserves parsing** (spec §7, §10): if `Limits.Le L L'`,
every text accepted by `Parser.parse L` is accepted by `Parser.parse L'`
with the same values.
-/
theorem Parser.parse_mono_limits {L L' : Limits} {t : Text} {vs : List Value}
    (h : Limits.Le L L') (hp : Parser.parse L t = .ok vs) : Parser.parse L' t = .ok vs :=
  (parse_correct L' t vs).mpr (((parse_correct L t vs).mp hp).monoLimits h)

/-- In `Keeps` form: widening default limits satisfies the `parse` obligation of `Extends`. -/
theorem Limits.Le.keeps_parse {L L' : Limits} (h : Limits.Le L L') :
    Keeps (fun t => (Parser.parse L t).mapError (·.code.name))
          (fun t => (Parser.parse L' t).mapError (·.code.name)) := by
  intro t vs hp
  cases h0 : Parser.parse L t with
  | error e => simp [h0, Except.mapError] at hp
  | ok vs' =>
    simp only [h0, Except.mapError, Except.ok.injEq] at hp
    subst hp
    simp [Parser.parse_mono_limits h h0, Except.mapError]

namespace Extends

/-- What the old version can express, the new one can. -/
theorem expresses {old new : Version} (h : Extends old new) {v : Value} (hv : old.Expresses v) :
    new.Expresses v := by
  obtain ⟨t, vs, hp, hm⟩ := hv
  exact ⟨t, vs, h.parse t vs hp, hm⟩

/-- The hash of a value the old version can express is the same. -/
theorem hash {old new : Version} (h : Extends old new) {v : Value} (hv : old.Expresses v) :
    new.hash v = old.hash v :=
  h.hashAll [v] (by simpa using hv)

/-- The hash of an old file's values is the same, and so are their canonical forms. -/
theorem hashAll_parse {old new : Version} (h : Extends old new) {t : Text} {vs : List Value}
    (hp : old.parse t = .ok vs) :
    new.parse t = .ok vs ∧ new.hashAll vs = old.hashAll vs ∧ vs.map new.canonical = vs.map old.canonical := by
  have hx : ∀ v ∈ vs, old.Expresses v := fun v hv => ⟨t, vs, hp, hv⟩
  refine ⟨h.parse t vs hp, h.hashAll vs hx, ?_⟩
  exact List.map_congr_left fun v hv => h.canonical v (hx v hv)

/-- Self-describing JSON an old version writes, the new one reads as the old one does. -/
theorem readHausJson_write {old new : Version} (h : Extends old new) {v w : Value}
    (hr : old.readHausJson (old.writeHausJson v) = .ok w) (hv : old.Expresses v) :
    new.readHausJson (new.writeHausJson v) = .ok w := by
  rw [h.writeHausJson v hv]; exact h.readHausJson _ _ hr

theorem refl (V : Version) : Extends V V where
  parse := Keeps.refl _
  canonical _ _ := rfl
  hashAll _ _ := rfl
  builtin _ T h := ⟨T, h, fun _ _ => rfl, fun _ _ => rfl, Keeps.refl _⟩
  schema _ types h := ⟨types, h, fun _ T hT => ⟨T, hT, fun _ _ => rfl, fun _ _ => rfl, Keeps.refl _⟩⟩
  writeHausJson _ _ := rfl
  readHausJson := Keeps.refl _
  readImport := Keeps.refl _
  limits := Limits.Le.refl _
  maxValueLength := Nat.le_refl _
  codes := List.Subset.refl _
  fixed _ _ h := .inl h
  compactAll _ _ := rfl
  minimisedAll _ _ := rfl

theorem sameType_trans {a b : Version} (hab : Extends a b) {T T' T'' : TypeV}
    (s1 : a.SameType T T') (s2 : b.SameType T' T'') : a.SameType T T'' :=
  ⟨fun v hv => (s2.1 v (hab.expresses hv)).trans (s1.1 v hv),
   fun v hv => (s2.2.1 v (hab.expresses hv)).trans (s1.2.1 v hv),
   s1.2.2.trans s2.2.2⟩

theorem trans {a b c : Version} (hab : Extends a b) (hbc : Extends b c) : Extends a c where
  parse := hab.parse.trans hbc.parse
  canonical v hv := (hbc.canonical v (hab.expresses hv)).trans (hab.canonical v hv)
  hashAll vs hv := (hbc.hashAll vs fun v hm => hab.expresses (hv v hm)).trans (hab.hashAll vs hv)
  builtin name T h := by
    obtain ⟨T', h', s1⟩ := hab.builtin name T h
    obtain ⟨T'', h'', s2⟩ := hbc.builtin name T' h'
    exact ⟨T'', h'', sameType_trans hab s1 s2⟩
  schema s types h := by
    obtain ⟨types', h', s1⟩ := hab.schema s types h
    obtain ⟨types'', h'', s2⟩ := hbc.schema s types' h'
    refine ⟨types'', h'', fun name T hT => ?_⟩
    obtain ⟨T', hT', e1⟩ := s1 name T hT
    obtain ⟨T'', hT'', e2⟩ := s2 name T' hT'
    exact ⟨T'', hT'', sameType_trans hab e1 e2⟩
  writeHausJson v hv := (hbc.writeHausJson v (hab.expresses hv)).trans (hab.writeHausJson v hv)
  readHausJson := hab.readHausJson.trans hbc.readHausJson
  readImport := hab.readImport.trans hbc.readImport
  limits := hab.limits.trans hbc.limits
  maxValueLength := Nat.le_trans hab.maxValueLength hbc.maxValueLength
  codes := List.Subset.trans hab.codes hbc.codes
  fixed t c h := by
    rcases hab.fixed t c h with h' | ⟨vs, hp⟩
    · exact hbc.fixed t c h'
    · exact .inr ⟨vs, hbc.parse t vs hp⟩
  compactAll vs hv := (hbc.compactAll vs fun v hm => hab.expresses (hv v hm)).trans (hab.compactAll vs hv)
  minimisedAll vs hv := (hbc.minimisedAll vs fun v hm => hab.expresses (hv v hm)).trans (hab.minimisedAll vs hv)

end Extends

/-! ## Security & spec-bug carve-out (`ExtendsExcept`, spec §10)

Spec §10 allows a narrow exception to unconditional `Extends` when a security
/ DoS vulnerability or an unambiguous specification contradiction can only be
fixed by rejecting pathological inputs or tightening a limit. `ExtendsExcept Bad
old new` states that `new` extends `old` on every input outside the explicitly
named pathological class `Bad : Text → Prop`: error codes still never leave the
catalogue, and on every non-`Bad` input and every value expressible outside
`Bad`, parsing, canonical form, hash, built-in types, schemas, JSON mappings,
and layouts agree identically.

When `Bad = fun _ => False` (no carve-out), `ExtendsExcept` is equivalent to
`Extends` (`ExtendsExcept.iff_extends`). Across two releases with carve-outs
`B1` and `B2`, the combined carve-out is `fun t => B1 t ∨ B2 t`
(`ExtendsExcept.trans`), so every security tightening remains audited.
-/

/-- The values a version can express via texts outside the carve-out `Bad`. -/
def Version.ExpressesExcept (Bad : Text → Prop) (V : Version) (v : Value) : Prop :=
  ∃ t vs, ¬ Bad t ∧ V.parse t = .ok vs ∧ v ∈ vs

/-- `r'` reads everything `r` reads outside `Bad`, as `r` does. -/
def KeepsExcept {α : Type} (Bad : Text → Prop) (r r' : Reads α) : Prop :=
  ∀ t a, ¬ Bad t → r t = .ok a → r' t = .ok a

/-- Two types agree on every value `V` expresses outside `Bad` and on every JSON text outside `Bad`. -/
def Version.SameTypeExcept (Bad : Text → Prop) (V : Version) (T T' : TypeV) : Prop :=
  (∀ v, V.ExpressesExcept Bad v → T'.decode v = T.decode v) ∧
  (∀ v, V.ExpressesExcept Bad v → T'.toJson v = T.toJson v) ∧
  KeepsExcept Bad T.fromJson T'.fromJson

/-- Two schemas have the same types, agreeing outside `Bad`. -/
def Version.SameTypesExcept (Bad : Text → Prop) (V : Version) (types types' : String → Option TypeV) : Prop :=
  ∀ name T, types name = some T → ∃ T', types' name = some T' ∧ V.SameTypeExcept Bad T T'

/--
**`new` extends `old` outside `Bad`** (spec §10, security & spec-bug carve-out):
identical to `Extends old new` on every text and schema outside `Bad` and every
value expressible outside `Bad`; when `Bad` is empty (`∀ t, ¬ Bad t`), default
limits may also only grow. Error codes never leave the catalogue.
-/
structure ExtendsExcept (Bad : Text → Prop) (old new : Version) : Prop where
  parse : KeepsExcept Bad old.parse new.parse
  canonical : ∀ v, old.ExpressesExcept Bad v → new.canonical v = old.canonical v
  hashAll : ∀ vs, (∀ v ∈ vs, old.ExpressesExcept Bad v) → new.hashAll vs = old.hashAll vs
  builtin : ∀ name T, old.builtin name = some T → ∃ T', new.builtin name = some T' ∧ old.SameTypeExcept Bad T T'
  schema : ∀ s types, ¬ Bad s → old.schema s = some types →
    ∃ types', new.schema s = some types' ∧ old.SameTypesExcept Bad types types'
  writeHausJson : ∀ v, old.ExpressesExcept Bad v → new.writeHausJson v = old.writeHausJson v
  readHausJson : KeepsExcept Bad old.readHausJson new.readHausJson
  readImport : KeepsExcept Bad old.readImport new.readImport
  limits : (∀ t, ¬ Bad t) → Limits.Le old.limits new.limits
  maxValueLength : (∀ t, ¬ Bad t) → old.maxValueLength ≤ new.maxValueLength
  codes : old.codes ⊆ new.codes
  fixed : ∀ t c, ¬ Bad t → old.fixed t = some c → new.fixed t = some c ∨ ∃ vs, new.parse t = .ok vs
  compactAll : ∀ vs, (∀ v ∈ vs, old.ExpressesExcept Bad v) → new.compactAll vs = old.compactAll vs
  minimisedAll : ∀ vs, (∀ v ∈ vs, old.ExpressesExcept Bad v) → new.minimisedAll vs = old.minimisedAll vs

theorem Version.expressesExcept_false {V : Version} {v : Value} :
    V.ExpressesExcept (fun _ => False) v ↔ V.Expresses v := by
  constructor
  · rintro ⟨t, vs, -, hp, hm⟩; exact ⟨t, vs, hp, hm⟩
  · rintro ⟨t, vs, hp, hm⟩; exact ⟨t, vs, not_false, hp, hm⟩

theorem Version.expressesExcept_mono {B1 B2 : Text → Prop} (h : ∀ t, B1 t → B2 t) {V : Version} {v : Value}
    (hv : V.ExpressesExcept B2 v) : V.ExpressesExcept B1 v := by
  obtain ⟨t, vs, hnb, hp, hm⟩ := hv
  exact ⟨t, vs, fun hb => hnb (h t hb), hp, hm⟩

namespace ExtendsExcept

/-- Every unconditional `Extends` is an `ExtendsExcept` with an empty carve-out (`False`). -/
theorem of_extends {old new : Version} (h : Extends old new) : ExtendsExcept (fun _ => False) old new where
  parse t a _ hp := h.parse t a hp
  canonical v hv := h.canonical v (Version.expressesExcept_false.mp hv)
  hashAll vs hv := h.hashAll vs fun v hm => Version.expressesExcept_false.mp (hv v hm)
  builtin name T hb := by
    obtain ⟨T', hT', s1, s2, s3⟩ := h.builtin name T hb
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_false.mp hv),
      fun v hv => s2 v (Version.expressesExcept_false.mp hv), fun t a _ hr => s3 t a hr⟩
  schema s types _ hs := by
    obtain ⟨types', h', st⟩ := h.schema s types hs
    refine ⟨types', h', fun name T hT => ?_⟩
    obtain ⟨T', hT', s1, s2, s3⟩ := st name T hT
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_false.mp hv),
      fun v hv => s2 v (Version.expressesExcept_false.mp hv), fun t a _ hr => s3 t a hr⟩
  writeHausJson v hv := h.writeHausJson v (Version.expressesExcept_false.mp hv)
  readHausJson t a _ hr := h.readHausJson t a hr
  readImport t a _ hr := h.readImport t a hr
  limits _ := h.limits
  maxValueLength _ := h.maxValueLength
  codes := h.codes
  fixed t c _ hf := h.fixed t c hf
  compactAll vs hv := h.compactAll vs fun v hm => Version.expressesExcept_false.mp (hv v hm)
  minimisedAll vs hv := h.minimisedAll vs fun v hm => Version.expressesExcept_false.mp (hv v hm)

/-- An empty carve-out (`False`) recovers unconditional `Extends`. -/
theorem to_extends {old new : Version} (h : ExtendsExcept (fun _ => False) old new) : Extends old new where
  parse t a hp := h.parse t a not_false hp
  canonical v hv := h.canonical v (Version.expressesExcept_false.mpr hv)
  hashAll vs hv := h.hashAll vs fun v hm => Version.expressesExcept_false.mpr (hv v hm)
  builtin name T hb := by
    obtain ⟨T', hT', s1, s2, s3⟩ := h.builtin name T hb
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_false.mpr hv),
      fun v hv => s2 v (Version.expressesExcept_false.mpr hv), fun t a hr => s3 t a not_false hr⟩
  schema s types hs := by
    obtain ⟨types', h', st⟩ := h.schema s types not_false hs
    refine ⟨types', h', fun name T hT => ?_⟩
    obtain ⟨T', hT', s1, s2, s3⟩ := st name T hT
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_false.mpr hv),
      fun v hv => s2 v (Version.expressesExcept_false.mpr hv), fun t a hr => s3 t a not_false hr⟩
  writeHausJson v hv := h.writeHausJson v (Version.expressesExcept_false.mpr hv)
  readHausJson t a hr := h.readHausJson t a not_false hr
  readImport t a hr := h.readImport t a not_false hr
  limits := h.limits (fun _ => not_false)
  maxValueLength := h.maxValueLength (fun _ => not_false)
  codes := h.codes
  fixed t c hf := h.fixed t c not_false hf
  compactAll vs hv := h.compactAll vs fun v hm => Version.expressesExcept_false.mpr (hv v hm)
  minimisedAll vs hv := h.minimisedAll vs fun v hm => Version.expressesExcept_false.mpr (hv v hm)

theorem iff_extends {old new : Version} : ExtendsExcept (fun _ => False) old new ↔ Extends old new :=
  ⟨to_extends, of_extends⟩

theorem refl (V : Version) : ExtendsExcept (fun _ => False) V V :=
  of_extends (Extends.refl V)

/-- Values expressible in `a` outside `B1 ∨ B2` are expressible in `b` outside `B2`. -/
theorem expresses_right {B1 B2 : Text → Prop} {a b : Version} (hab : ExtendsExcept B1 a b) {v : Value}
    (hv : a.ExpressesExcept (fun t => B1 t ∨ B2 t) v) : b.ExpressesExcept B2 v := by
  obtain ⟨t, vs, hnb, hp, hm⟩ := hv
  exact ⟨t, vs, fun h2 => hnb (.inr h2), hab.parse t vs (fun h1 => hnb (.inl h1)) hp, hm⟩

theorem sameType_trans {B1 B2 : Text → Prop} {a b : Version} (hab : ExtendsExcept B1 a b) {T T' T'' : TypeV}
    (s1 : a.SameTypeExcept B1 T T') (s2 : b.SameTypeExcept B2 T' T'') :
    a.SameTypeExcept (fun t => B1 t ∨ B2 t) T T'' :=
  ⟨fun v hv => (s2.1 v (expresses_right hab hv)).trans
      (s1.1 v (Version.expressesExcept_mono (fun _ => Or.inl) hv)),
   fun v hv => (s2.2.1 v (expresses_right hab hv)).trans
      (s1.2.1 v (Version.expressesExcept_mono (fun _ => Or.inl) hv)),
   fun t x hnb hr => s2.2.2 t x (fun h2 => hnb (.inr h2)) (s1.2.2 t x (fun h1 => hnb (.inl h1)) hr)⟩

theorem trans {B1 B2 : Text → Prop} {a b c : Version}
    (hab : ExtendsExcept B1 a b) (hbc : ExtendsExcept B2 b c) :
    ExtendsExcept (fun t => B1 t ∨ B2 t) a c where
  parse t vs hnb hp := hbc.parse t vs (fun h2 => hnb (.inr h2)) (hab.parse t vs (fun h1 => hnb (.inl h1)) hp)
  canonical v hv :=
    (hbc.canonical v (expresses_right hab hv)).trans
      (hab.canonical v (Version.expressesExcept_mono (fun _ => Or.inl) hv))
  hashAll vs hv :=
    (hbc.hashAll vs fun v hm => expresses_right hab (hv v hm)).trans
      (hab.hashAll vs fun v hm => Version.expressesExcept_mono (fun _ => Or.inl) (hv v hm))
  builtin name T h := by
    obtain ⟨T', h', s1⟩ := hab.builtin name T h
    obtain ⟨T'', h'', s2⟩ := hbc.builtin name T' h'
    exact ⟨T'', h'', sameType_trans hab s1 s2⟩
  schema s types hnb h := by
    obtain ⟨types', h', s1⟩ := hab.schema s types (fun h1 => hnb (.inl h1)) h
    obtain ⟨types'', h'', s2⟩ := hbc.schema s types' (fun h2 => hnb (.inr h2)) h'
    refine ⟨types'', h'', fun name T hT => ?_⟩
    obtain ⟨T', hT', e1⟩ := s1 name T hT
    obtain ⟨T'', hT'', e2⟩ := s2 name T' hT'
    exact ⟨T'', hT'', sameType_trans hab e1 e2⟩
  writeHausJson v hv :=
    (hbc.writeHausJson v (expresses_right hab hv)).trans
      (hab.writeHausJson v (Version.expressesExcept_mono (fun _ => Or.inl) hv))
  readHausJson t x hnb hr :=
    hbc.readHausJson t x (fun h2 => hnb (.inr h2)) (hab.readHausJson t x (fun h1 => hnb (.inl h1)) hr)
  readImport t x hnb hr :=
    hbc.readImport t x (fun h2 => hnb (.inr h2)) (hab.readImport t x (fun h1 => hnb (.inl h1)) hr)
  limits h := (hab.limits fun t h1 => h t (.inl h1)).trans (hbc.limits fun t h2 => h t (.inr h2))
  maxValueLength h :=
    Nat.le_trans (hab.maxValueLength fun t h1 => h t (.inl h1)) (hbc.maxValueLength fun t h2 => h t (.inr h2))
  codes := List.Subset.trans hab.codes hbc.codes
  fixed t code hnb hf := by
    rcases hab.fixed t code (fun h1 => hnb (.inl h1)) hf with hf' | ⟨vs, hp⟩
    · exact hbc.fixed t code (fun h2 => hnb (.inr h2)) hf'
    · exact .inr ⟨vs, hbc.parse t vs (fun h2 => hnb (.inr h2)) hp⟩
  compactAll vs hv :=
    (hbc.compactAll vs fun v hm => expresses_right hab (hv v hm)).trans
      (hab.compactAll vs fun v hm => Version.expressesExcept_mono (fun _ => Or.inl) (hv v hm))
  minimisedAll vs hv :=
    (hbc.minimisedAll vs fun v hm => expresses_right hab (hv v hm)).trans
      (hab.minimisedAll vs fun v hm => Version.expressesExcept_mono (fun _ => Or.inl) (hv v hm))

/-- Weakening a carve-out to a larger set `B2 ⊇ B1`. -/
theorem mono {B1 B2 : Text → Prop} (hsub : ∀ t, B1 t → B2 t) {a b : Version}
    (h : ExtendsExcept B1 a b) : ExtendsExcept B2 a b where
  parse t vs hnb hp := h.parse t vs (fun h1 => hnb (hsub t h1)) hp
  canonical v hv := h.canonical v (Version.expressesExcept_mono hsub hv)
  hashAll vs hv := h.hashAll vs fun v hm => Version.expressesExcept_mono hsub (hv v hm)
  builtin name T hb := by
    obtain ⟨T', hT', s1, s2, s3⟩ := h.builtin name T hb
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_mono hsub hv),
      fun v hv => s2 v (Version.expressesExcept_mono hsub hv),
      fun t x hnb hr => s3 t x (fun h1 => hnb (hsub t h1)) hr⟩
  schema s types hnb hs := by
    obtain ⟨types', h', st⟩ := h.schema s types (fun h1 => hnb (hsub s h1)) hs
    refine ⟨types', h', fun name T hT => ?_⟩
    obtain ⟨T', hT', s1, s2, s3⟩ := st name T hT
    exact ⟨T', hT', fun v hv => s1 v (Version.expressesExcept_mono hsub hv),
      fun v hv => s2 v (Version.expressesExcept_mono hsub hv),
      fun t x hnb hr => s3 t x (fun h1 => hnb (hsub t h1)) hr⟩
  writeHausJson v hv := h.writeHausJson v (Version.expressesExcept_mono hsub hv)
  readHausJson t x hnb hr := h.readHausJson t x (fun h1 => hnb (hsub t h1)) hr
  readImport t x hnb hr := h.readImport t x (fun h1 => hnb (hsub t h1)) hr
  limits hnb := h.limits fun t h1 => hnb t (hsub t h1)
  maxValueLength hnb := h.maxValueLength fun t h1 => hnb t (hsub t h1)
  codes := h.codes
  fixed t c hnb hf := h.fixed t c (fun h1 => hnb (hsub t h1)) hf
  compactAll vs hv := h.compactAll vs fun v hm => Version.expressesExcept_mono hsub (hv v hm)
  minimisedAll vs hv := h.minimisedAll vs fun v hm => Version.expressesExcept_mono hsub (hv v hm)

end ExtendsExcept

/-! ## Multi-axis schema editions & versioned standard modules (spec §10, §13.2)

Because 1.0 rejects `#haus 2` schema files (`version-directive`) and versioned
standard module imports like `import std/time@2 (Instant)` (`schema-syntax`),
`old.schema` returns `none` on every such text. Extending `schema` only where
`old.schema` returned `none` satisfies unconditional `Extends` without touching
wire data, canonical form, hashes, layouts, or existing schemas.
-/

/--
Extending a version's `schema` resolver on texts where `old.schema` returned
`none` (e.g. `#haus 2` schema/rule editions or `import std/time@2` syntax)
preserves `Extends` unconditionally.
-/
theorem extends_new_edition (old : Version) (extra : Text → Option (String → Option TypeV)) :
    Extends old { old with
      schema := fun s => match old.schema s with
        | some types => some types
        | none => extra s } where
  parse := Keeps.refl _
  canonical _ _ := rfl
  hashAll _ _ := rfl
  builtin _ T h := ⟨T, h, fun _ _ => rfl, fun _ _ => rfl, Keeps.refl _⟩
  schema s types h := by
    refine ⟨types, ?_, fun _ T hT => ⟨T, hT, fun _ _ => rfl, fun _ _ => rfl, Keeps.refl _⟩⟩
    simp [h]
  writeHausJson _ _ := rfl
  readHausJson := Keeps.refl _
  readImport := Keeps.refl _
  limits := Limits.Le.refl _
  maxValueLength := Nat.le_refl _
  codes := List.Subset.refl _
  fixed _ _ h := .inl h
  compactAll _ _ := rfl
  minimisedAll _ _ := rfl

/-! ## This version -/

/--
The built-in types without parameters (§13): the prelude's and `std/time`'s.
`std/uuid`'s `Uuid` is not a separate `Ty` constructor: its resolved schema
shape is `closed < Uuid String >` (`uuidShape`, matching
`Haus.SchemaFile.builtinTy`), and its RFC 9562 rule lives in
`spec/std/uuid.schema.haus` and is enforced by `Haus.RuleLang` (`uuidTypeV`).
-/
def builtinTy : String → Option Ty
  | "String" => some .string | "Bytes" => some .bytes | "Bool" => some .bool
  | "Int" => some (.int .int) | "Decimal" => some .decimal | "Any" => some .any
  | "Float32" => some (.float .f32) | "Float64" => some (.float .f64)
  | "Int8" => some (.int (.signed 8)) | "Int16" => some (.int (.signed 16))
  | "Int32" => some (.int (.signed 32)) | "Int64" => some (.int (.signed 64))
  | "UInt8" => some (.int (.unsigned 8)) | "UInt16" => some (.int (.unsigned 16))
  | "UInt32" => some (.int (.unsigned 32)) | "UInt64" => some (.int (.unsigned 64))
  | name => (Time.TimeType.all.find? (·.name == name)).map .time

/-- The live schema of `std/uuid` (`spec/std/uuid.schema.haus`), with its RFC 9562 rule. -/
def uuidSchemaText : String := include_str "../../std/uuid.schema.haus"

/-- `std/uuid`'s rules as the rule engine loads them. -/
def uuidRules : RuleLang.Rules := (RuleLang.load uuidSchemaText.toList).toOption.getD default

/-- `std/uuid#Uuid`'s resolved schema shape: `closed < Uuid String >`. -/
def uuidShape : Ty := .variant true [.positional "Uuid" [.string]]

/-- Whether `s` is accepted by `std/uuid`'s live RFC 9562 rule. -/
@[irreducible] def checkUuid (s : String) : Bool :=
  (RuleLang.checkCase uuidRules "Uuid" [.text s]).isNone

/-- Decoding with a type, written as the value the encoder writes. -/
def decoder (env : Env) (t : Ty) (v : Value) : Option Value := (decode env t v).toOption.map encode

/-- The code of a schema error, by its name. -/
def Schema.Error.codeName (e : Schema.Error) : String := (e.code.map Code.name).getD ""

/-- `std/uuid#Uuid` as a `TypeV`: its `closed < Uuid String >` shape refined by `std/uuid.schema.haus`. -/
def uuidTypeV (L : Limits) : TypeV where
  decode v := match decode ⟨[]⟩ uuidShape v with
    | .ok (.case "Uuid" [.str s]) => if checkUuid s then some (encode (.case "Uuid" [.str s])) else none
    | _ => none
  toJson v := match decode ⟨[]⟩ uuidShape v with
    | .ok (x@(.case "Uuid" [.str s])) => if checkUuid s then (writeJson ⟨[]⟩ uuidShape x).toOption else none
    | _ => none
  fromJson text := match (readJson L ⟨[]⟩ uuidShape text).mapError Schema.Error.codeName with
    | .error c => .error c
    | .ok (x@(.case "Uuid" [.str s])) =>
      if checkUuid s then .ok (encode x) else .error Code.ruleRejected.name
    | .ok _ => .error Code.typeMismatch.name

#guard (uuidTypeV {}).decode (.variant "Uuid" [.str "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"]) ==
  some (.variant "Uuid" [.str "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"])
#guard (uuidTypeV {}).decode (.variant "Uuid" [.str "0190C7A8-5b6e-7d3f-9a41-6c2e8f1b0d57"]) == none
#guard (uuidTypeV {}).decode (.variant "Uuid" [.str "not-a-uuid"]) == none

/-- A type of this version, with the default limits `L`. -/
def typeV (L : Limits) (env : Env) (t : Ty) : TypeV where
  decode := decoder env t
  toJson v := match decode env t v with
    | .ok x => (writeJson env t x).toOption
    | .error _ => none
  fromJson text := ((readJson L env t text).map encode).mapError Schema.Error.codeName

/--
The version this model describes. Schema files are parsed outside Lean
(the TypeScript binding's resolver, `scripts/schema-types.ts`), so the
resolver is a parameter: a schema text's types, or `none` when it is
rejected. So are the codes the conformance suite fixes (`fixed`: its error
cases, which `haus-ref --suite` checks against `parse`).
-/
def current (resolve : Text → Option Env) (fixed : Text → Option String := fun _ => none) : Version where
  limits := {}
  maxValueLength := ({} : Stream.Options).maxValueLength
  codes := Code.all.map Code.name
  parse t := (Parser.parse {} t).mapError (·.code.name)
  fixed := fixed
  canonical := Canonical.canonical
  hashAll := Canonical.canonicalAll
  builtin name :=
    if name == "Uuid" then some (uuidTypeV {})
    else (builtinTy name).map (typeV {} ⟨[]⟩)
  schema s := (resolve s).map fun env name => (env.lookup name).map fun _ => typeV {} env (.ref name)
  writeHausJson := JSON.writeHausJson
  readHausJson t := (JSON.readHausJson {} t).mapError (·.code.name)
  readImport t := (JSON.readImport {} t).mapError (·.code.name)
  compactAll := Layout.compactAll
  minimisedAll := Layout.minimisedAll

/-- `hash v` of this version hashes the canonical form of `v` (§12). -/
theorem current_hash (resolve : Text → Option Env) (fixed : Text → Option String) (v : Value) :
    (current resolve fixed).hash v = Canonical.canonical v := rfl

/--
Every code this version's parser reports is in its catalogue, but for
running out of fuel, which no valid text does (`parse_complete`).
-/
theorem current_parse_code (resolve : Text → Option Env) (fixed : Text → Option String) {t : Text} {c : String}
    (h : (current resolve fixed).parse t = .error c) :
    c ∈ (current resolve fixed).codes ∨ c = Code.outOfFuel.name := by
  simp only [current] at h ⊢
  cases hp : Parser.parse {} t with
  | ok vs => rw [hp] at h; cases h
  | error e =>
    rw [hp] at h
    simp only [Except.mapError, Except.error.injEq] at h
    subst h
    by_cases he : e.code = .outOfFuel
    · exact .inr (by rw [he])
    · exact .inl (List.mem_map.mpr ⟨e.code, Code.mem_all _ he, rfl⟩)

/-- The current version extends itself; each release proves it extends the one before. -/
theorem current_extends_self (resolve : Text → Option Env) (fixed : Text → Option String) :
    Extends (current resolve fixed) (current resolve fixed) :=
  .refl _

end Haus
