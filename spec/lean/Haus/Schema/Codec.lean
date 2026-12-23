import Haus.Schema.RoundTrip
import Haus.Schema.Secrets

/-!
# The codec contract (spec §13.4) — X1

A codec gives a named type a host type of the application's choosing. It
runs after the type's schema: it reads the value the schema decoded
(`Typed`) into its host type, or rejects it, and writes a host value back as
a decoded value, which the schema's encoder writes out. So a codec is a pair
of functions on decoded values (`Codec`); it never sees the text, and it
can't change how the schema decodes.

Packages' rules (packages.md §6) are the common case: a check that keeps the
decoded value and only accepts or rejects it (`Codec.check`); a rule's
rejection has its own code, `rule-rejected` (`Codec.ruleRejected`), and an
application's codec's `codec-rejected` (`Codec.rejected`). For every codec
that keeps the value (`Codec.Keeps`, which every check does), the laws of
§13.4 hold, proven here once, so a package's rule or an application's codec
gets them without a proof of
its own:

- **It accepts only what the schema accepts** (`decode_ok`, `decode_schema`):
  by construction, it reads only what the schema decoded.
- **It rejects more, never fewer** (`decode_error`): what the schema rejects,
  it rejects with the schema's error.
- **Decode, encode, decode is decode** (`decode_encode`): from the schema's
  round trip, `Schema.decode_encode`.
- **It doesn't change what a value means** (`decoded`, `encode_eq`,
  `encode_equiv`, `encode_agree`, `same_value`): what it decodes is the value
  the schema decoded, and encoding through it writes the value the schema's
  encoding writes, equal (§2) and in fact the same; so it is the input
  except where §15 says (`Agree`), and two codecs that both accept a value
  agree on what it is.

A codec whose host type keeps less than the value (a JavaScript `Date` for
an `Instant`, which drops the offset) doesn't keep the value, and §13.4
doesn't ask it to. It has one obligation left for decode, encode, decode:
what it writes is a value of the type that it reads back as the same host
value (`decode_encode_of`).
-/

namespace Haus.Schema
open Haus

/--
A codec (§13.4) with host type `H`: `read` takes the value the type's schema
decoded into the host type, or rejects it (`none`); `write` gives a host
value back as a decoded value, for the schema's encoder.
-/
structure Codec (H : Type) where
  read : Typed → Option H
  write : H → Typed

namespace Codec

variable {H : Type}

/-- The error of a value the schema accepts and the application's codec doesn't (`codec-rejected`). Its message is the binding's. -/
def rejected : Error := { path := [], reason := "rejected by the codec", code := some .codecRejected }

/--
The error of a value the schema accepts and a package's rule doesn't
(`rule-rejected`, packages.md §6), where the check is a package's rule: not
`codec-rejected`, which is an application's codec's alone. Its message is the
rule's reason.
-/
def ruleRejected : Error := { path := [], reason := "rejected by the rule", code := some .ruleRejected }

/-- Decoding with a codec: the schema first, then the codec on what it decoded. -/
def decode (c : Codec H) (env : Env) (t : Ty) (v : Value) : Except Error H :=
  match Schema.decode env t v with
  | .error e => .error e
  | .ok x =>
    match c.read x with
    | some h => .ok h
    | none => .error rejected

/-- Encoding with a codec: the host value as a decoded value, encoded by the schema (§15). -/
def encode (c : Codec H) (h : H) : Value := Schema.encode (c.write h)

/--
The codec keeps the value: a host value it read writes back as the decoded
value it was read from. What §13.4 asks of a binding's default host types.
-/
def Keeps (c : Codec H) : Prop := ∀ x h, c.read x = some h → c.write h = x

/--
A **check**: the host type is the decoded value itself, kept as it is, and
`p` says which values are accepted. A package's rule is one (packages.md §6).
-/
def check (p : Typed → Bool) : Codec Typed where
  read x := if p x then some x else none
  write := id

/-! ## It accepts only what the schema accepts, and rejects more -/

/-- What the codec accepts: exactly what it reads from a value the schema decoded. -/
theorem decode_ok {c : Codec H} {env : Env} {t : Ty} {v : Value} {h : H} :
    c.decode env t v = .ok h ↔ ∃ x, Schema.decode env t v = .ok x ∧ c.read x = some h := by
  unfold decode
  cases hd : Schema.decode env t v with
  | error e => simp
  | ok x =>
    cases hr : c.read x with
    | none => simp [hr]
    | some h' => simp [hr]

/-- **It accepts only what the schema accepts** (§13.4). -/
theorem decode_schema {c : Codec H} {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) : ∃ x, Schema.decode env t v = .ok x :=
  let ⟨x, hx, _⟩ := decode_ok.mp hc
  ⟨x, hx⟩

/-- **It rejects more, never fewer** (§13.4): what the schema rejects, the codec rejects, with the same error. -/
theorem decode_error {c : Codec H} {env : Env} {t : Ty} {v : Value} {e : Error}
    (he : Schema.decode env t v = .error e) : c.decode env t v = .error e := by
  simp [decode, he]

/-! ## Decode, encode, decode is decode -/

/--
**Decode, encode, decode is decode** (§13.4), for a codec that keeps the
value: what it encodes decodes back to the same host value.
-/
theorem decode_encode {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) : c.decode env t (c.encode h) = .ok h := by
  obtain ⟨x, hx, hr⟩ := decode_ok.mp hc
  have hw : c.write h = x := hk x h hr
  exact decode_ok.mpr ⟨x, by rw [encode, hw]; exact Schema.decode_encode hx, hr⟩

/--
**Decode, encode, decode is decode** for any codec, also one whose host type
keeps less than the value: when what it writes is a value of the type
(`hw`) that it reads back as the same host value (`hr`).
-/
theorem decode_encode_of {c : Codec H} {env : Env} {t : Ty} {h : H}
    (hw : ∃ v, Schema.decode env t v = .ok (c.write h)) (hr : c.read (c.write h) = some h) :
    c.decode env t (c.encode h) = .ok h :=
  let ⟨_, hv⟩ := hw
  decode_ok.mpr ⟨c.write h, Schema.decode_encode hv, hr⟩

/-- A codec that keeps the value meets the obligations of `decode_encode_of` for what it decoded. -/
theorem Keeps.obligations {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) :
    (∃ v, Schema.decode env t v = .ok (c.write h)) ∧ c.read (c.write h) = some h := by
  obtain ⟨x, hx, hr⟩ := decode_ok.mp hc
  rw [hk x h hr]
  exact ⟨⟨v, hx⟩, hr⟩

/-! ## The value's meaning doesn't change -/

/-- **The decoded value is the schema's** (§13.4): a codec that keeps the value holds what the schema decoded. -/
theorem decoded {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) : Schema.decode env t v = .ok (c.write h) := by
  obtain ⟨x, hx, hr⟩ := decode_ok.mp hc
  rw [hk x h hr]; exact hx

/-- The same, as the rules of §15: the type accepts the value, decoded as what the codec holds. -/
theorem dec {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) : Dec env t v (c.write h) :=
  decode_iff.mp (decoded hk hc)

/-- Encoding through the codec writes what the schema's encoding of the decoded value writes. -/
theorem encode_eq {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H} {x : Typed}
    (hc : c.decode env t v = .ok h) (hx : Schema.decode env t v = .ok x) :
    c.encode h = Schema.encode x := by
  have := (decoded hk hc).symm.trans hx
  simp only [Except.ok.injEq] at this
  rw [encode, this]

/--
**Encoding through the codec gives a value equal to the decoded one** (§2,
§13.4): equal to what the schema's encoding of the value the schema decoded
gives, so the same canonical form and hash (§12).
-/
theorem encode_equiv {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H} {x : Typed}
    (hc : c.decode env t v = .ok h) (hx : Schema.decode env t v = .ok x) :
    Value.Equiv (c.encode h) (Schema.encode x) := by
  rw [encode_eq hk hc hx]; rfl

/-- Encoding through the codec gives the input back, except where §15 says (`Agree`). -/
theorem encode_agree {c : Codec H} (hk : c.Keeps) {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : c.decode env t v = .ok h) : Agree env t v (c.encode h) :=
  Schema.encode_agree (decoded hk hc)

/--
**Codecs agree on what a value is** (§13.4, "Codecs are part of the
application"): two codecs that keep the value and both accept a value
decode it to the same value, and encode it the same. They may disagree only
on what they accept.
-/
theorem same_value {H' : Type} {c : Codec H} {c' : Codec H'} (hk : c.Keeps) (hk' : c'.Keeps)
    {env : Env} {t : Ty} {v : Value} {h : H} {h' : H'}
    (hc : c.decode env t v = .ok h) (hc' : c'.decode env t v = .ok h') :
    c.write h = c'.write h' ∧ c.encode h = c'.encode h' := by
  have := (decoded hk hc).symm.trans (decoded hk' hc')
  simp only [Except.ok.injEq] at this
  exact ⟨this, by rw [encode, encode, this]⟩

/-! ## Checks -/

/-- A check keeps the value. -/
theorem check_keeps (p : Typed → Bool) : (check p).Keeps := by
  intro x h hr
  simp only [check] at hr
  split at hr
  · simp only [Option.some.injEq] at hr; subst hr; rfl
  · simp at hr

/-- A check accepts exactly the values the schema decoded that pass it, and holds them as decoded. -/
theorem check_decode {p : Typed → Bool} {env : Env} {t : Ty} {v : Value} {x : Typed} :
    (check p).decode env t v = .ok x ↔ Schema.decode env t v = .ok x ∧ p x = true := by
  rw [decode_ok]
  constructor
  · rintro ⟨y, hy, hr⟩
    simp only [check] at hr
    split at hr
    · simp only [Option.some.injEq] at hr; subst hr; exact ⟨hy, by assumption⟩
    · simp at hr
  · rintro ⟨hx, hp⟩
    exact ⟨x, hx, by simp [check, hp]⟩

/-- A check encodes as the schema does. -/
theorem check_encode (p : Typed → Bool) (x : Typed) : (check p).encode x = Schema.encode x := rfl

/-- Decode, encode, decode is decode, for a check. -/
theorem check_decode_encode {p : Typed → Bool} {env : Env} {t : Ty} {v : Value} {x : Typed}
    (hc : (check p).decode env t v = .ok x) : (check p).decode env t (Schema.encode x) = .ok x :=
  decode_encode (check_keeps p) hc

/-! ## Rule + application codec composition (spec §13.4, packages.md §6) -/

/--
Decoding with a package rule (`rule : Typed → Bool`): the schema runs first,
then the rule on the decoded value, reporting `rule-rejected` on failure.
-/
def decodeRule (rule : Typed → Bool) (env : Env) (t : Ty) (v : Value) : Except Error Typed :=
  match Schema.decode env t v with
  | .error e => .error e
  | .ok x => if rule x then .ok x else .error ruleRejected

/--
Composing a package rule with an application codec into a single `Codec`:
the rule gates `c.read`, and `write` stays `c.write`.
-/
def compose (rule : Typed → Bool) (c : Codec H) : Codec H where
  read x := if rule x then c.read x else none
  write := c.write

/--
Decoding with a package rule and an application codec (spec §13.4,
packages.md §6): schema first, then the package rule (`rule-rejected`),
then the application codec (`codec-rejected`).
-/
def decodeWithRule (rule : Typed → Bool) (c : Codec H) (env : Env) (t : Ty) (v : Value) : Except Error H :=
  match decodeRule rule env t v with
  | .error e => .error e
  | .ok x =>
    match c.read x with
    | some h => .ok h
    | none => .error rejected

theorem compose_keeps {rule : Typed → Bool} {c : Codec H} (hk : c.Keeps) : (compose rule c).Keeps := by
  intro x h hr
  simp only [compose] at hr
  split at hr
  · exact hk x h hr
  · simp at hr

theorem decodeRule_ok {rule : Typed → Bool} {env : Env} {t : Ty} {v : Value} {x : Typed} :
    decodeRule rule env t v = .ok x ↔ Schema.decode env t v = .ok x ∧ rule x = true := by
  unfold decodeRule
  cases hd : Schema.decode env t v with
  | error e => simp
  | ok y =>
    cases hr : rule y with
    | false =>
      simp only [hr, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq]
      constructor
      · intro h; cases h
      · rintro ⟨rfl, hx⟩; rw [hr] at hx; cases hx
    | true =>
      simp only [hr, ↓reduceIte, Except.ok.injEq, iff_self_and]
      rintro rfl; exact hr

theorem decodeRule_error {rule : Typed → Bool} {env : Env} {t : Ty} {v : Value} {e : Error}
    (he : Schema.decode env t v = .error e) : decodeRule rule env t v = .error e := by
  simp [decodeRule, he]

theorem decodeRule_rejected {rule : Typed → Bool} {env : Env} {t : Ty} {v : Value} {x : Typed}
    (hx : Schema.decode env t v = .ok x) (hr : rule x = false) :
    decodeRule rule env t v = .error ruleRejected := by
  simp [decodeRule, hx, hr]

theorem decodeRule_encode {rule : Typed → Bool} {env : Env} {t : Ty} {v : Value} {x : Typed}
    (hd : decodeRule rule env t v = .ok x) : decodeRule rule env t (Schema.encode x) = .ok x := by
  obtain ⟨hx, hr⟩ := decodeRule_ok.mp hd
  exact decodeRule_ok.mpr ⟨Schema.decode_encode hx, hr⟩

theorem decodeWithRule_ok {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty} {v : Value} {h : H} :
    decodeWithRule rule c env t v = .ok h ↔
      ∃ x, Schema.decode env t v = .ok x ∧ rule x = true ∧ c.read x = some h := by
  unfold decodeWithRule decodeRule
  cases hd : Schema.decode env t v with
  | error e => simp
  | ok x =>
    cases hr : rule x with
    | false => simp [hr]
    | true =>
      cases hc : c.read x with
      | none => simp [hr, hc]
      | some h' => simp [hr, hc]

theorem decodeWithRule_ok_iff_compose {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty}
    {v : Value} {h : H} :
    decodeWithRule rule c env t v = .ok h ↔ (compose rule c).decode env t v = .ok h := by
  rw [decodeWithRule_ok, decode_ok]
  constructor
  · rintro ⟨x, hx, hr, hc⟩; exact ⟨x, hx, by simp [compose, hr, hc]⟩
  · rintro ⟨x, hx, hrc⟩
    simp only [compose] at hrc
    split at hrc
    · exact ⟨x, hx, by assumption, hrc⟩
    · simp at hrc

/-- Schema rejection runs before both the rule and the application codec. -/
theorem decodeWithRule_schema_error {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty}
    {v : Value} {e : Error} (he : Schema.decode env t v = .error e) :
    decodeWithRule rule c env t v = .error e := by
  simp [decodeWithRule, decodeRule, he]

/-- **Rule runs before codec**: when the schema accepts `v` as `x` and `rule x = false`,
    `decodeWithRule` always returns `rule-rejected`, regardless of `c`. -/
theorem decodeWithRule_rule_before_codec {rule : Typed → Bool} (c : Codec H) {env : Env} {t : Ty}
    {v : Value} {x : Typed} (hx : Schema.decode env t v = .ok x) (hr : rule x = false) :
    decodeWithRule rule c env t v = .error ruleRejected := by
  simp [decodeWithRule, decodeRule, hx, hr]

/-- Any error from `decodeRule` (schema or `rule-rejected`) is preserved verbatim by `decodeWithRule`. -/
theorem decodeWithRule_rule_error {rule : Typed → Bool} (c : Codec H) {env : Env} {t : Ty}
    {v : Value} {e : Error} (he : decodeRule rule env t v = .error e) :
    decodeWithRule rule c env t v = .error e := by
  simp [decodeWithRule, he]

/-- **A codec cannot override rule rejection**: no application codec can turn a `rule-rejected`
    result into `.ok` or a different error. -/
theorem decodeWithRule_codec_cannot_override_rule {rule : Typed → Bool} {env : Env} {t : Ty}
    {v : Value} (he : decodeRule rule env t v = .error ruleRejected) (c : Codec H) :
    decodeWithRule rule c env t v = .error ruleRejected :=
  decodeWithRule_rule_error c he

/-- When both schema and rule accept `v` as `x` and the application codec rejects `x`, the error is `codec-rejected`. -/
theorem decodeWithRule_codec_rejected {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty}
    {v : Value} {x : Typed} (hx : Schema.decode env t v = .ok x) (hr : rule x = true)
    (hc : c.read x = none) :
    decodeWithRule rule c env t v = .error rejected := by
  simp [decodeWithRule, decodeRule, hx, hr, hc]

theorem rejected_ne_ruleRejected : rejected ≠ ruleRejected := by
  intro h
  have : rejected.code = ruleRejected.code := congrArg Error.code h
  simp [rejected, ruleRejected] at this

/--
**Rule isolation across application codecs**: two different application codecs
`c` and `c'` composed with the same package rule reject the exact same values
with `rule-rejected`.
-/
theorem decodeWithRule_rule_isolation {H' : Type} (rule : Typed → Bool) (c : Codec H) (c' : Codec H')
    (env : Env) (t : Ty) (v : Value) :
    decodeWithRule rule c env t v = .error ruleRejected ↔
    decodeWithRule rule c' env t v = .error ruleRejected := by
  unfold decodeWithRule
  cases hd : decodeRule rule env t v with
  | error e => simp
  | ok x =>
    cases hc : c.read x <;> cases hc' : c'.read x <;> simp [hc, hc', rejected_ne_ruleRejected]

/-- Two codecs over the same rule that keep the value agree on the decoded and encoded value whenever both accept. -/
theorem decodeWithRule_same_value {H' : Type} {rule : Typed → Bool} {c : Codec H} {c' : Codec H'}
    (hk : c.Keeps) (hk' : c'.Keeps) {env : Env} {t : Ty} {v : Value} {h : H} {h' : H'}
    (hc : decodeWithRule rule c env t v = .ok h) (hc' : decodeWithRule rule c' env t v = .ok h') :
    c.write h = c'.write h' ∧ c.encode h = c'.encode h' := by
  exact same_value (compose_keeps hk) (compose_keeps hk')
    (decodeWithRule_ok_iff_compose.mp hc) (decodeWithRule_ok_iff_compose.mp hc')

/-- **Decode, encode, decode is decode** for rule + value-preserving application codec (§13.4). -/
theorem decodeWithRule_encode {rule : Typed → Bool} {c : Codec H} (hk : c.Keeps)
    {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : decodeWithRule rule c env t v = .ok h) :
    decodeWithRule rule c env t (c.encode h) = .ok h := by
  rw [decodeWithRule_ok_iff_compose] at hc ⊢
  exact decode_encode (compose_keeps hk) hc

/-- Decode, encode, decode for a lossy application codec composed with a rule. -/
theorem decodeWithRule_encode_of {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty} {h : H}
    (hw : ∃ v, Schema.decode env t v = .ok (c.write h)) (hp : rule (c.write h) = true)
    (hr : c.read (c.write h) = some h) :
    decodeWithRule rule c env t (c.encode h) = .ok h :=
  let ⟨_, hv⟩ := hw
  decodeWithRule_ok.mpr ⟨c.write h, Schema.decode_encode hv, hp, hr⟩

/-- Encoding through a value-preserving rule + codec gives the input back except where §15 says (`Agree`). -/
theorem decodeWithRule_encode_agree {rule : Typed → Bool} {c : Codec H} (hk : c.Keeps)
    {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : decodeWithRule rule c env t v = .ok h) :
    Agree env t v (c.encode h) :=
  encode_agree (compose_keeps hk) (decodeWithRule_ok_iff_compose.mp hc)

/-! ## `Secret` redaction with rules and codecs (spec §13.4, §15) -/

/-- Prepending a container path `p` to an error's path, from the outside in. -/
def underPath {α : Type} : List Seg → Except Error α → Except Error α
  | [], r => r
  | s :: p, r => under s (underPath p r)

theorem underPath_ok {α : Type} (p : List Seg) (a : α) : underPath p (.ok a) = .ok a := by
  induction p with
  | nil => rfl
  | cons s p ih => simp [underPath, ih, under]

theorem underPath_error {α : Type} (p : List Seg) (e : Error) :
    (underPath p (.error e) : Except Error α) = .error { e with path := p ++ e.path } := by
  induction p with
  | nil => rfl
  | cons s p ih => simp only [underPath, ih, under, List.cons_append]

/--
Redacting any error inside `s` `Secret` wrappers to `secretError core`
(`invalid-secret`, spec §13.4 & §15), so schema, rule, and codec rejections
are indistinguishable and leak nothing of the value or rejection reason.
-/
def redactSecret {α : Type} (s : Nat) (core : Ty) (r : Except Error α) : Except Error α :=
  match s, r with
  | 0, r => r
  | _ + 1, .ok a => .ok a
  | _ + 1, .error _ => .error (secretError core)

/--
Decoding with a package rule and an application codec under `Secret`
redaction (spec §13.4 & §15): when `t` unfolds through at least one `Secret`,
any schema error, `rule-rejected`, or `codec-rejected` collapses to
`secretError core` (`invalid-secret`) with empty relative path.
-/
def decodeWithRuleSecret (rule : Typed → Bool) (c : Codec H) (env : Env) (t : Ty) (v : Value) : Except Error H :=
  match whnf env env.fuel t with
  | .error r => reject (whnfCode r) r
  | .ok (s, core) => redactSecret s core (decodeWithRule rule c env t v)

/-- Outside `Secret` (`s = 0`), `decodeWithRuleSecret` is `decodeWithRule`. -/
theorem decodeWithRuleSecret_plain {rule : Typed → Bool} {c : Codec H} {env : Env} {t core : Ty} {v : Value}
    (hw : whnf env env.fuel t = .ok (0, core)) :
    decodeWithRuleSecret rule c env t v = decodeWithRule rule c env t v := by
  simp [decodeWithRuleSecret, hw, redactSecret]

/-- `Secret` redaction never changes which values succeed or what they decode to. -/
theorem decodeWithRuleSecret_ok {rule : Typed → Bool} {c : Codec H} {env : Env} {t : Ty}
    {v : Value} {h : H} :
    decodeWithRuleSecret rule c env t v = .ok h ↔ decodeWithRule rule c env t v = .ok h := by
  unfold decodeWithRuleSecret
  cases hw : whnf env env.fuel t with
  | error r =>
    have hs : Schema.decode env t v = reject (whnfCode r) r := by simp [Schema.decode, hw]
    simp [decodeWithRule_schema_error hs, reject, fail]
  | ok sc =>
    obtain ⟨s, core⟩ := sc
    cases s with
    | zero => simp [redactSecret]
    | succ s =>
      cases hd : decodeWithRule rule c env t v <;> simp [redactSecret]

/-- Under `Secret`, any error from `decodeWithRuleSecret` is `secretError core` (`invalid-secret`, path `[]`). -/
theorem decodeWithRuleSecret_error {rule : Typed → Bool} {c : Codec H} {env : Env} {t core : Ty}
    {s : Nat} {v : Value} {e : Error}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (he : decodeWithRuleSecret rule c env t v = .error e) :
    e = secretError core ∧ e.code = some .invalidSecret ∧ e.path = [] := by
  unfold decodeWithRuleSecret at he
  rw [hw] at he
  cases hd : decodeWithRule rule c env t v with
  | ok _ => simp [hd, redactSecret] at he
  | error _ =>
    simp only [hd, redactSecret, Except.error.injEq] at he
    subst he
    exact ⟨rfl, rfl, rfl⟩

/-- Under `Secret`, a schema error collapses to `invalid-secret`. -/
theorem decodeWithRuleSecret_schema_error {rule : Typed → Bool} {c : Codec H} {env : Env} {t core : Ty}
    {s : Nat} {v : Value} {e : Error}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (he : Schema.decode env t v = .error e) :
    decodeWithRuleSecret rule c env t v = .error (secretError core) := by
  simp [decodeWithRuleSecret, hw, decodeWithRule_schema_error he, redactSecret]

/-- Under `Secret`, `rule-rejected` collapses to `invalid-secret`. -/
theorem decodeWithRuleSecret_rule_rejected {rule : Typed → Bool} {c : Codec H} {env : Env} {t core : Ty}
    {s : Nat} {v : Value} {x : Typed}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (hx : Schema.decode env t v = .ok x) (hr : rule x = false) :
    decodeWithRuleSecret rule c env t v = .error (secretError core) := by
  simp [decodeWithRuleSecret, hw, decodeWithRule_rule_before_codec c hx hr, redactSecret]

/-- Under `Secret`, `codec-rejected` collapses to `invalid-secret`. -/
theorem decodeWithRuleSecret_codec_rejected {rule : Typed → Bool} {c : Codec H} {env : Env} {t core : Ty}
    {s : Nat} {v : Value} {x : Typed}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (hx : Schema.decode env t v = .ok x) (hr : rule x = true) (hc : c.read x = none) :
    decodeWithRuleSecret rule c env t v = .error (secretError core) := by
  simp [decodeWithRuleSecret, hw, decodeWithRule_codec_rejected hx hr hc, redactSecret]

/--
**No leak under `Secret` (spec §13.4, §15)**: for any two values, rules, and
application codecs, any rejection under a `Secret` produces the exact same
`invalid-secret` error, leaking neither the input value nor whether schema,
rule, or codec rejected it.
-/
theorem decodeWithRuleSecret_indistinguishable {H₁ H₂ : Type}
    {r₁ r₂ : Typed → Bool} {c₁ : Codec H₁} {c₂ : Codec H₂}
    {env : Env} {t core : Ty} {s : Nat} {v₁ v₂ : Value} {e₁ e₂ : Error}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (h₁ : decodeWithRuleSecret r₁ c₁ env t v₁ = .error e₁)
    (h₂ : decodeWithRuleSecret r₂ c₂ env t v₂ = .error e₂) :
    e₁ = e₂ ∧ e₁.code = some .invalidSecret ∧ e₁.path = [] := by
  obtain ⟨rfl, hc, hp⟩ := decodeWithRuleSecret_error hw h₁
  obtain ⟨rfl, -, -⟩ := decodeWithRuleSecret_error hw h₂
  exact ⟨rfl, hc, hp⟩

/--
When a `Secret` sits at path `p` inside a container, any schema, rule, or
codec error collapses to `invalid-secret` at path `p` with no inner path
segments or value leaked.
-/
theorem decodeWithRuleSecret_at_path {rule : Typed → Bool} {c : Codec H}
    {env : Env} {t core : Ty} {s : Nat} {v : Value} {p : List Seg} {e : Error}
    (hw : whnf env env.fuel t = .ok (s + 1, core))
    (he : underPath p (decodeWithRuleSecret rule c env t v) = .error e) :
    e = { secretError core with path := p } ∧ e.code = some .invalidSecret ∧ e.path = p := by
  cases hd : decodeWithRuleSecret rule c env t v with
  | ok a => rw [hd, underPath_ok] at he; cases he
  | error e₀ =>
    rw [hd, underPath_error] at he
    simp only [Except.error.injEq] at he
    obtain ⟨rfl, -, -⟩ := decodeWithRuleSecret_error hw hd
    subst he
    exact ⟨by simp [secretError], rfl, by simp [secretError]⟩

/-- Decode, encode, decode holds under `Secret` redaction for value-preserving codecs. -/
theorem decodeWithRuleSecret_encode {rule : Typed → Bool} {c : Codec H} (hk : c.Keeps)
    {env : Env} {t : Ty} {v : Value} {h : H}
    (hc : decodeWithRuleSecret rule c env t v = .ok h) :
    decodeWithRuleSecret rule c env t (c.encode h) = .ok h :=
  decodeWithRuleSecret_ok.mpr (decodeWithRule_encode hk (decodeWithRuleSecret_ok.mp hc))

/-- A value-preserving codec cannot smuggle a secret past `encodeWith` when `reveal = false`. -/
theorem encodeWith_no_secret_leak_codec {rule : Typed → Bool} {c : Codec H} (hk : c.Keeps)
    {env : Env} {t : Ty} {v : Value} {h : H} {w : Value}
    (hc : decodeWithRuleSecret rule c env t v = .ok h)
    (he : encodeWith env t false (c.write h) = .ok w) :
    (c.write h).hasSecret = false := by
  have hd : Schema.decode env t v = .ok (c.write h) :=
    decoded (compose_keeps hk) (decodeWithRule_ok_iff_compose.mp (decodeWithRuleSecret_ok.mp hc))
  exact encodeWith_no_secret_leak hd he

end Codec
end Haus.Schema
