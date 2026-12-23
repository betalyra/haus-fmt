import Haus.Json.Evolution
import Haus.Schema.Correct
import Haus.RuleLang.Syntax

/-!
# Schema evolution & SemVer (spec §13.3, `packages.md`, `rules.md` §11)

This module formalizes §13.3's SemVer compatibility guarantees directly on
`Haus.Schema.decode`, reusing `Env.Minor`, `MinorTy`, `MinorFields`,
`MinorCases`, and `Older` from `Haus.Json.Evolution` so that a single
compatibility relation governs both haus decoding and schema-based JSON:

1. **Both directions of minor compatibility** (`Env.Minor env env'`):
   - **Newer data, older reader (`older_decodes_newer`):** if `decode env' t' v = .ok x'`,
     then `∃ y, decode env t v = .ok y ∧ Older x' y` (new optional fields in open
     records are ignored, and new tags in open variants decode to `Typed.unknown`).
   - **Older data, newer reader (`newer_decodes_older`):** if `decode env t v = .ok x`
     and `ListedOnly env t v` (the older value uses only fields and tags listed in
     `env`, formalizing `packages.versions.unlisted-reserved`), then
     `decode env' t' v = .ok x` with the exact same decoded value.

2. **Tightness of §13.3's Major column:** concrete counterexample theorems showing
   that adding a required field (including a `Maybe` field without `?`), adding an
   optional field or tag to a `closed` type, toggling `open` ↔ `closed`, toggling
   optional ↔ required, removing a field or tag, or changing a field's type or a
   tag's payload breaks compatibility.

3. **Verified, decidable SemVer checker (`checkMinor`, `classifyBump`):** an
   executable checker over resolved environments with a soundness proof
   `checkMinor_sound : checkMinor old new = true → old.Minor new`, so any schema
   pair passing `checkMinor` inherits `older_decodes_newer`, `newer_decodes_older`,
   and `older_reads_newer` (JSON). Also includes a conservative rule-change
   classifier (`classifyRuleChange`) respecting the undecidability boundary of
   `rules.md` §11 (messages, `by`, and examples are `.patch`; any rule-logic
   change is `.major`).
-/

namespace Haus.Schema
open Haus

/-! ## Direction 1: Newer data, older reader (`older_decodes_newer`) -/

section OlderDecodesNewer

variable {env env' : Env}

/-- If the newer record has no missing required fields, neither does the older one. -/
theorem missing?_minor {cl : Bool} {fs fs' : List Field} (h : MinorFields env cl fs fs')
    {input : List (String × Value)} (hm : missing? fs' input = none) :
    missing? fs input = none := by
  simp only [missing?, Option.map_eq_none_iff, List.find?_eq_none] at hm ⊢
  intro f hf
  obtain ⟨f', hf', hk, ho⟩ := h.mem f hf
  have := hm f' hf'
  rwa [hk, ho] at this

mutual
theorem Dec.olderDec (hE : env.Minor env') :
    ∀ {t' : Ty} {v : Value} {x' : Typed},
      Dec env' t' v x' → ∀ {t : Ty}, MinorTy env t t' → ∃ y, Dec env t v y ∧ Older x' y
  | _, _, _, .intro hw hc => fun ht => by
    obtain ⟨c, hw', hmc⟩ := whnf_minor_ok hE ht hw
    obtain ⟨y, hc', ho⟩ := hc.olderDec hE hmc
    exact ⟨y.hide _, .intro hw' hc', ho.hide _⟩

theorem Core.olderDec (hE : env.Minor env') :
    ∀ {c' : Ty} {v : Value} {x' : Typed},
      Core env' c' v x' → ∀ {c : Ty}, MinorTy env c c' → ∃ y, Core env c v y ∧ Older x' y
  | _, _, _, .string s => fun h => by cases h; exact ⟨.str s, .string s, .refl _⟩
  | _, _, _, .bytes bs => fun h => by cases h; exact ⟨.bytes bs, .bytes bs, .refl _⟩
  | _, _, _, .int hn hr => fun h => by cases h; exact ⟨.int _, .int hn hr, .refl _⟩
  | _, _, _, .float hx => fun h => by cases h; exact ⟨.float _ _, .float hx, .refl _⟩
  | _, _, _, .floatTag hx => fun h => by cases h; exact ⟨.float _ _, .floatTag hx, .refl _⟩
  | _, _, _, .decimal a => fun h => by cases h; exact ⟨.decimal a, .decimal a, .refl _⟩
  | _, _, _, .any v => fun h => by cases h; exact ⟨.any v, .any v, .refl _⟩
  | _, _, _, .time hc => fun h => by cases h; exact ⟨.time _ _, .time hc, .refl _⟩
  | _, _, _, .uuid hc => fun h => by cases h; exact ⟨.uuid _, .uuid hc, .refl _⟩
  | _, _, _, .array hi => fun h => by
    cases h with
    | array ht =>
      obtain ⟨ys, hi', ho⟩ := hi.olderDec hE ht
      exact ⟨.arr ys, .array hi', .arr ho⟩
  | _, _, _, .map he => fun h => by
    cases h with
    | map ht =>
      obtain ⟨ys, he', ho⟩ := he.olderDec hE ht
      exact ⟨.map ys, .map he', .map ho⟩
  | _, _, _, .record hm hf => fun h => by
    cases h with
    | record hmf =>
      obtain ⟨ys, hf', ho⟩ := hf.olderDec hE hmf
      exact ⟨.record ys, .record (missing?_minor hmf hm) hf', .record ho⟩
  | _, _, _, .bare hc => fun h => by
    cases h with
    | variant hmc _ =>
      rcases caseOf?_minor hE hmc _ with ⟨-, h2⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, rfl, -, -⟩
      · rw [hc] at h2; cases h2
      · rw [hc] at h2; cases h2
        cases hmc0 with
        | bare => exact ⟨.case _ [], .bare h1, .refl _⟩
      · exact ⟨.unknown _ [], .unknown h1, .unknown [] []⟩
  | _, _, _, .recordCase hc hd => fun h => by
    cases h with
    | variant hmc _ =>
      rcases caseOf?_minor hE hmc _ with ⟨-, h2⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, rfl, -, -⟩
      · rw [hc] at h2; cases h2
      · rw [hc] at h2; cases h2
        cases hmc0 with
        | record hmf =>
          obtain ⟨y, hd', ho⟩ := hd.olderDec hE (.record hmf)
          exact ⟨.case _ [y], .recordCase h1 hd', .case (.cons ho .nil)⟩
      · exact ⟨.unknown _ [_], .unknown h1, .unknown [_] [_]⟩
  | _, _, _, .positional hc ha => fun h => by
    cases h with
    | variant hmc _ =>
      rcases caseOf?_minor hE hmc _ with ⟨-, h2⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, rfl, -, -⟩
      · rw [hc] at h2; cases h2
      · rw [hc] at h2; cases h2
        cases hmc0 with
        | positional hmts =>
          obtain ⟨ys, ha', ho⟩ := ha.olderDec hE hmts
          exact ⟨.case _ ys, .positional h1 ha', .case ho⟩
      · exact ⟨.unknown _ _, .unknown h1, .unknown _ _⟩
  | _, _, _, .unknown hc => fun h => by
    cases h with
    | variant hmc _ =>
      rcases caseOf?_minor hE hmc _ with ⟨h1, -⟩ | ⟨_, _, _, h2, -⟩ | ⟨_, _, _, _, h2⟩
      · exact ⟨.unknown _ _, .unknown h1, .refl _⟩
      · rw [hc] at h2; cases h2
      · rw [hc] at h2; cases h2

theorem Items.olderDec (hE : env.Minor env') :
    ∀ {t' : Ty} {xs : List Value} {ys' : List Typed},
      Items env' t' xs ys' → ∀ {t : Ty}, MinorTy env t t' → ∃ ys, Items env t xs ys ∧ OlderList ys' ys
  | _, _, _, .nil => fun _ => ⟨[], .nil, .nil⟩
  | _, _, _, .cons hx hs => fun ht => by
    obtain ⟨y, hx', ho⟩ := hx.olderDec hE ht
    obtain ⟨ys, hs', hos⟩ := hs.olderDec hE ht
    exact ⟨y :: ys, .cons hx' hs', .cons ho hos⟩

theorem Entries.olderDec (hE : env.Minor env') :
    ∀ {t' : Ty} {fs : List (String × Value)} {ys' : List (String × Typed)},
      Entries env' t' fs ys' → ∀ {t : Ty}, MinorTy env t t' → ∃ ys, Entries env t fs ys ∧ OlderEntries ys' ys
  | _, _, _, .nil => fun _ => ⟨[], .nil, .nil⟩
  | _, _, _, .cons hx hs => fun ht => by
    obtain ⟨y, hx', ho⟩ := hx.olderDec hE ht
    obtain ⟨ys, hs', hos⟩ := hs.olderDec hE ht
    exact ⟨(_, y) :: ys, .cons hx' hs', .cons ho hos⟩

theorem Fields.olderDec (hE : env.Minor env') :
    ∀ {cl : Bool} {fields' : List Field} {fs : List (String × Value)} {ys' : List (String × Typed)},
      Fields env' cl fields' fs ys' → ∀ {fields : List Field}, MinorFields env cl fields fields' →
        ∃ ys, Fields env cl fields fs ys ∧ OlderFields ys' ys
  | _, _, _, _, .nil => fun _ => ⟨[], .nil, .nil⟩
  | _, _, _, _, .keep hf' hx hs => fun hmf => by
    obtain ⟨ys, hs', hos⟩ := hs.olderDec hE hmf
    rcases find_minorFields _ hmf with ⟨-, h2⟩ | ⟨f, f2, h1, h2, hmt⟩ | ⟨h1, hcl, -⟩
    · rw [hf'] at h2; cases h2
    · rw [hf'] at h2; cases h2
      obtain ⟨y, hx', ho⟩ := hx.olderDec hE hmt
      exact ⟨(_, y) :: ys, .keep h1 hx' hs', .keep ho hos⟩
    · subst hcl
      exact ⟨ys, .skip h1 hs', .drop hos⟩
  | _, _, _, _, .skip hf' hs => fun hmf => by
    rcases find_minorFields _ hmf with ⟨h1, -⟩ | ⟨_, _, _, h2, -⟩ | ⟨_, _, _, h2⟩
    · obtain ⟨ys, hs', hos⟩ := hs.olderDec hE hmf
      exact ⟨ys, .skip h1 hs', hos⟩
    · rw [hf'] at h2; cases h2
    · rw [hf'] at h2; cases h2

theorem Args.olderDec (hE : env.Minor env') :
    ∀ {ts' : List Ty} {xs : List Value} {ys' : List Typed},
      Args env' ts' xs ys' → ∀ {ts : List Ty}, MinorTys env ts ts' → ∃ ys, Args env ts xs ys ∧ OlderList ys' ys
  | _, _, _, .nil => fun h => by cases h; exact ⟨[], .nil, .nil⟩
  | _, _, _, .cons hx hs => fun h => by
    cases h with
    | cons ht hts =>
      obtain ⟨y, hx', ho⟩ := hx.olderDec hE ht
      obtain ⟨ys, hs', hos⟩ := hs.olderDec hE hts
      exact ⟨y :: ys, .cons hx' hs', .cons ho hos⟩
end

/--
**Newer data, older reader** (spec §13.3): when `env'` is a later minor version
of `env` and `t'` is the newer version of `t`, every value `decode env' t'`
accepts as `x'` is accepted by `decode env t` as a `y` with `Older x' y`
(new optional fields ignored, new variant tags decoded to `Typed.unknown`).
-/
theorem older_decodes_newer (hE : env.Minor env') {t t' : Ty} (ht : MinorTy env t t')
    {v : Value} {x' : Typed} (hd : decode env' t' v = .ok x') :
    ∃ y, decode env t v = .ok y ∧ Older x' y := by
  obtain ⟨y, hd', ho⟩ := (decode_iff.mp hd).olderDec hE ht
  exact ⟨y, decode_iff.mpr hd', ho⟩

/-- Named-type form of `older_decodes_newer`. -/
theorem older_decodes_newer_name (hE : env.Minor env') {n : String} {d : Ty}
    (hn : env.lookup n = some d) {v : Value} {x' : Typed}
    (hd : decode env' (.ref n) v = .ok x') :
    ∃ y, decode env (.ref n) v = .ok y ∧ Older x' y :=
  older_decodes_newer hE (.ref (by simp [hn])) hd

end OlderDecodesNewer

/-! ## Direction 2: Older data, newer reader (`newer_decodes_older`) -/

mutual
/--
`ListedOnly env t v` (formalizing `packages.versions.unlisted-reserved`, §13.3):
viewed at type `t` in `env`, the value `v` uses only fields listed in `env`'s
records and only tags listed in `env`'s variants (no skipped unknown fields,
no `Typed.unknown` tags).
-/
inductive ListedOnly (env : Env) : Ty → Value → Prop
  | intro {t s c v} : whnf env env.fuel t = .ok (s, c) → ListedCore env c v → ListedOnly env t v

inductive ListedCore (env : Env) : Ty → Value → Prop
  | string (s : String) : ListedCore env .string (.str s)
  | bytes (bs : List UInt8) : ListedCore env .bytes (.bytes bs)
  | int {k a} : ListedCore env (.int k) (.num a)
  | float {k a} : ListedCore env (.float k) (.num a)
  | floatTag {k tag} : ListedCore env (.float k) (.variant tag [])
  | decimal (a : String) : ListedCore env .decimal (.num a)
  | any (v : Value) : ListedCore env .any v
  | time {k s} : ListedCore env (.time k) (.variant k.name [.str s])
  | uuid {s} : ListedCore env .uuid (.variant "Uuid" [.str s])
  | array {t xs} : ListedItems env t xs → ListedCore env (.array t) (.arr xs)
  | map {t fs} : ListedEntries env t fs → ListedCore env (.map t) (.record fs)
  | record {cl fields fs} : ListedFields env fields fs → ListedCore env (.record cl fields) (.record fs)
  | bare {cl cases tag tag'} : caseOf? env cases tag = some (.bare tag') →
      ListedCore env (.variant cl cases) (.variant tag [])
  | recordCase {cl cases tag tag' cl' fields a} : caseOf? env cases tag = some (.record tag' cl' fields) →
      ListedOnly env (.record cl' fields) a → ListedCore env (.variant cl cases) (.variant tag [a])
  | positional {cl cases tag tag' ts xs} : caseOf? env cases tag = some (.positional tag' ts) →
      ListedArgs env ts xs → ListedCore env (.variant cl cases) (.variant tag xs)

inductive ListedItems (env : Env) : Ty → List Value → Prop
  | nil {t} : ListedItems env t []
  | cons {t x xs} : ListedOnly env t x → ListedItems env t xs → ListedItems env t (x :: xs)

inductive ListedEntries (env : Env) : Ty → List (String × Value) → Prop
  | nil {t} : ListedEntries env t []
  | cons {t k x fs} : ListedOnly env t x → ListedEntries env t fs → ListedEntries env t ((k, x) :: fs)

/-- Every field in the record value is listed in `fields`, and its value is `ListedOnly`. -/
inductive ListedFields (env : Env) : List Field → List (String × Value) → Prop
  | nil {fields} : ListedFields env fields []
  | keep {fields k x fs f} : fieldOf? fields k = some f → ListedOnly env f.ty x →
      ListedFields env fields fs → ListedFields env fields ((k, x) :: fs)

inductive ListedArgs (env : Env) : List Ty → List Value → Prop
  | nil : ListedArgs env [] []
  | cons {t ts x xs} : ListedOnly env t x → ListedArgs env ts xs → ListedArgs env (t :: ts) (x :: xs)
end

section NewerDecodesOlder

variable {env env' : Env}

/-- Symmetric counterpart of `whnf_minor_ok`: `whnf` succeeding in `env` succeeds in `env'`. -/
theorem whnf_minor_ok_left (hE : env.Minor env') {t t' : Ty} (h : MinorTy env t t') {r : Nat × Ty}
    (hw : whnf env env.fuel t = .ok r) :
    ∃ c', whnf env' env'.fuel t' = .ok (r.1, c') ∧ MinorTy env r.2 c' := by
  have := whnf_minor_fuel hE h
  rw [hw] at this
  revert this
  cases whnf env' env'.fuel t' with
  | error _ => simp [WhnfRel]
  | ok r' => intro h; exact ⟨r'.2, by rw [h.1], h.2⟩

/-- Every required field of the newer record was already required in the older one. -/
theorem MinorFields.mem_req : ∀ {cl : Bool} {fs fs' : List Field}, MinorFields env cl fs fs' →
    ∀ f' ∈ fs', f'.optional = false → ∃ f ∈ fs, f.key = f'.key ∧ f.optional = false
  | _, _, _, .nil => by simp
  | _, _, _, .cons _ hr => by
    intro f' hf' ho
    rcases List.mem_cons.mp hf' with rfl | hf'
    · exact ⟨_, List.mem_cons_self .., rfl, ho⟩
    · obtain ⟨f, h1, h2⟩ := hr.mem_req f' hf' ho
      exact ⟨f, List.mem_cons_of_mem _ h1, h2⟩
  | _, _, _, .add hr _ => by
    intro f' hf' ho
    rcases List.mem_cons.mp hf' with rfl | hf'
    · simp [Field.optional] at ho
    · exact hr.mem_req f' hf' ho

/-- Since every new field is optional, no required field can be missing in the newer record. -/
theorem missing?_minor_older {cl : Bool} {fs fs' : List Field} (h : MinorFields env cl fs fs')
    {input : List (String × Value)} (hm : missing? fs input = none) :
    missing? fs' input = none := by
  simp only [missing?, Option.map_eq_none_iff, List.find?_eq_none] at hm ⊢
  intro f' hf'
  cases ho : f'.optional with
  | true => simp
  | false =>
    obtain ⟨f, hf, hk, hfo⟩ := h.mem_req f' hf' ho
    have := hm f hf
    rwa [hfo, hk] at this

mutual
theorem Dec.newer (hE : env.Minor env') :
    ∀ {t t' : Ty} {v : Value} {x : Typed},
      Dec env t v x → MinorTy env t t' → ListedOnly env t v → Dec env' t' v x
  | _, _, _, _, .intro hw hc, ht, .intro hwl hlc => by
    rw [hw] at hwl; cases hwl
    obtain ⟨c', hw', hmc⟩ := whnf_minor_ok_left hE ht hw
    exact .intro hw' (hc.newer hE hmc hlc)

theorem Core.newer (hE : env.Minor env') :
    ∀ {c c' : Ty} {v : Value} {x : Typed},
      Core env c v x → MinorTy env c c' → ListedCore env c v → Core env' c' v x
  | _, _, _, _, .string s, .string, _ => .string s
  | _, _, _, _, .bytes bs, .bytes, _ => .bytes bs
  | _, _, _, _, .int hn hr, .int _, _ => .int hn hr
  | _, _, _, _, .float hx, .float _, _ => .float hx
  | _, _, _, _, .floatTag hx, .float _, _ => .floatTag hx
  | _, _, _, _, .decimal a, .decimal, _ => .decimal a
  | _, _, _, _, .any v, .any, _ => .any v
  | _, _, _, _, .time hc, .time _, _ => .time hc
  | _, _, _, _, .uuid hc, .uuid, _ => .uuid hc
  | _, _, _, _, .array hi, .array ht, .array hli => .array (hi.newer hE ht hli)
  | _, _, _, _, .map he, .map ht, .map hle => .map (he.newer hE ht hle)
  | _, _, _, _, .record hm hf, .record hmf, .record hlf =>
    .record (missing?_minor_older hmf hm) (hf.newer hE hmf hlf)
  | _, _, _, _, .bare hc, .variant hmc _, _ => by
    rcases caseOf?_minor hE hmc _ with ⟨h1, -⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, -⟩
    · rw [hc] at h1; cases h1
    · rw [hc] at h1; cases h1
      cases hmc0 with
      | bare => exact .bare h2
    · rw [hc] at h1; cases h1
  | _, _, _, _, .recordCase hc hd, .variant hmc _, hl => by
    cases hl with
    | positional hcl => rw [hc] at hcl; cases hcl
    | recordCase hcl hld =>
      rw [hc] at hcl; cases hcl
      rcases caseOf?_minor hE hmc _ with ⟨h1, -⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, -⟩
      · rw [hc] at h1; cases h1
      · rw [hc] at h1; cases h1
        cases hmc0 with
        | record hmf => exact .recordCase h2 (hd.newer hE (.record hmf) hld)
      · rw [hc] at h1; cases h1
  | _, _, _, _, .positional hc ha, .variant hmc _, hl => by
    cases hl with
    | bare hcl => rw [hc] at hcl; cases hcl
    | recordCase hcl => rw [hc] at hcl; cases hcl
    | positional hcl hla =>
      rw [hc] at hcl; cases hcl
      rcases caseOf?_minor hE hmc _ with ⟨h1, -⟩ | ⟨c0, c0', h1, h2, hmc0⟩ | ⟨h1, -⟩
      · rw [hc] at h1; cases h1
      · rw [hc] at h1; cases h1
        cases hmc0 with
        | positional hmts => exact .positional h2 (ha.newer hE hmts hla)
      · rw [hc] at h1; cases h1
  | _, _, _, _, .unknown hc, .variant _ _, hl => by
    cases hl with
    | bare hcl => rw [hc] at hcl; cases hcl
    | recordCase hcl => rw [hc] at hcl; cases hcl
    | positional hcl => rw [hc] at hcl; cases hcl

theorem Items.newer (hE : env.Minor env') :
    ∀ {t t' : Ty} {xs : List Value} {ys : List Typed},
      Items env t xs ys → MinorTy env t t' → ListedItems env t xs → Items env' t' xs ys
  | _, _, _, _, .nil, _, .nil => .nil
  | _, _, _, _, .cons hx hs, ht, .cons hlx hls =>
    .cons (hx.newer hE ht hlx) (hs.newer hE ht hls)

theorem Entries.newer (hE : env.Minor env') :
    ∀ {t t' : Ty} {fs : List (String × Value)} {ys : List (String × Typed)},
      Entries env t fs ys → MinorTy env t t' → ListedEntries env t fs → Entries env' t' fs ys
  | _, _, _, _, .nil, _, .nil => .nil
  | _, _, _, _, .cons hx hs, ht, .cons hlx hls =>
    .cons (hx.newer hE ht hlx) (hs.newer hE ht hls)

theorem Fields.newer (hE : env.Minor env') :
    ∀ {cl : Bool} {fields fields' : List Field} {fs : List (String × Value)} {ys : List (String × Typed)},
      Fields env cl fields fs ys → MinorFields env cl fields fields' → ListedFields env fields fs →
        Fields env' cl fields' fs ys
  | _, _, _, _, _, .nil, _, .nil => .nil
  | _, _, _, _, _, .keep hf hx hs, hmf, .keep hfl hlx hls => by
    rw [hf] at hfl; cases hfl
    rcases find_minorFields _ hmf with ⟨h1, -⟩ | ⟨f1, f', h1, h2, hmt⟩ | ⟨h1, -⟩
    · rw [hf] at h1; cases h1
    · rw [hf] at h1; cases h1
      exact .keep h2 (hx.newer hE hmt hlx) (hs.newer hE hmf hls)
    · rw [hf] at h1; cases h1
  | _, _, _, _, _, .skip hf _, _, .keep hfl _ _ => by
    rw [hf] at hfl; cases hfl

theorem Args.newer (hE : env.Minor env') :
    ∀ {ts ts' : List Ty} {xs : List Value} {ys : List Typed},
      Args env ts xs ys → MinorTys env ts ts' → ListedArgs env ts xs → Args env' ts' xs ys
  | _, _, _, _, .nil, .nil, .nil => .nil
  | _, _, _, _, .cons hx hs, .cons ht hts, .cons hlx hls =>
    .cons (hx.newer hE ht hlx) (hs.newer hE hts hls)
end

/--
**Older data, newer reader** (spec §13.3, `packages.versions.unlisted-reserved`):
when `env'` is a later minor version of `env`, `t'` is the newer version of `t`,
and `v` uses only fields and tags listed in `env` (`ListedOnly env t v`), then
`decode env' t' v` succeeds with the **exact same** decoded value `x`.
-/
theorem newer_decodes_older (hE : env.Minor env') {t t' : Ty} (ht : MinorTy env t t')
    {v : Value} {x : Typed} (hd : decode env t v = .ok x) (hl : ListedOnly env t v) :
    decode env' t' v = .ok x :=
  decode_iff.mpr ((decode_iff.mp hd).newer hE ht hl)

/-- Named-type form of `newer_decodes_older`. -/
theorem newer_decodes_older_name (hE : env.Minor env') {n : String} {d : Ty}
    (hn : env.lookup n = some d) {v : Value} {x : Typed}
    (hd : decode env (.ref n) v = .ok x) (hl : ListedOnly env (.ref n) v) :
    decode env' (.ref n) v = .ok x :=
  newer_decodes_older hE (.ref (by simp [hn])) hd hl

/--
Necessity of `ListedOnly` (`packages.versions.unlisted-reserved`): without it,
an older writer emitting an unlisted field in an open record can collide with a
field added in a later minor version.
-/
theorem newer_decodes_older_needs_listedOnly :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int), .mk "b" true .string])]⟩
    let v : Value := .record [("a", .num "1"), ("b", .num "42")]
    old.Minor new ∧ (decode old (.ref "R") v).isOk = true ∧ (decode new (.ref "R") v).isOk = false := by
  refine ⟨?_, by decide, by decide⟩
  intro n t h
  simp only [Env.lookup, List.lookup] at h
  split at h
  · next he =>
    simp only [beq_iff_eq] at he; subst he; cases h
    exact ⟨_, rfl, .record (.cons (.int .int) (.add .nil (by simp)))⟩
  · cases h

end NewerDecodesOlder

/-! ## Tightness of §13.3's Major column (counterexamples)

Every row classified as **Major** in §13.3's compatibility table violates at
least one of `older_decodes_newer` or `newer_decodes_older` on a concrete
witness.
-/

section MajorCounterexamples

/-- Helper: `decode` returns `.ok`. -/
private def decOk (env : Env) (t : Ty) (v : Value) : Bool := (decode env t v).isOk

/-- Adding a required field (even of type `Maybe T`, without `?`) breaks `newer_decodes_older`. -/
theorem major_add_required_maybe_field :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int), .mk "b" false (.maybe (.int .int))])]⟩
    let v : Value := .record [("a", .num "1")]
    ListedOnly old (.ref "R") v ∧ decOk old (.ref "R") v = true ∧ decOk new (.ref "R") v = false := by
  refine ⟨?_, by decide, by decide⟩
  exact .intro rfl (.record (.keep rfl (.intro rfl .int) .nil))

/-- Adding an optional field to a `closed` record breaks `older_decodes_newer`. -/
theorem major_add_field_closed_record :
    let old : Env := ⟨[("R", .record true [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record true [.mk "a" false (.int .int), .mk "b" true (.int .int)])]⟩
    let v : Value := .record [("a", .num "1"), ("b", .num "2")]
    decOk new (.ref "R") v = true ∧ decOk old (.ref "R") v = false := by
  decide

/-- Adding a tag to a `closed` variant breaks `older_decodes_newer`. -/
theorem major_add_tag_closed_variant :
    let old : Env := ⟨[("V", .variant true [.bare "A"])]⟩
    let new : Env := ⟨[("V", .variant true [.bare "A", .bare "B"])]⟩
    let v : Value := .variant "B" []
    decOk new (.ref "V") v = true ∧ decOk old (.ref "V") v = false := by
  decide

/-- Making an open record `closed` breaks acceptance of valid open-record values (e.g. from peers). -/
theorem major_open_to_closed_record :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record true [.mk "a" false (.int .int)])]⟩
    let v : Value := .record [("a", .num "1"), ("extra", .num "2")]
    decOk old (.ref "R") v = true ∧ decOk new (.ref "R") v = false := by
  decide

/-- Making an open variant `closed` breaks acceptance of valid open-variant values (unknown tags). -/
theorem major_open_to_closed_variant :
    let old : Env := ⟨[("V", .variant false [.bare "A"])]⟩
    let new : Env := ⟨[("V", .variant true [.bare "A"])]⟩
    let v : Value := .variant "B" []
    decOk old (.ref "V") v = true ∧ decOk new (.ref "V") v = false := by
  decide

/-- Making a `closed` record open breaks `older_decodes_newer`. -/
theorem major_closed_to_open_record :
    let old : Env := ⟨[("R", .record true [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let v : Value := .record [("a", .num "1"), ("extra", .num "2")]
    decOk new (.ref "R") v = true ∧ decOk old (.ref "R") v = false := by
  decide

/-- Making a `closed` variant open breaks `older_decodes_newer`. -/
theorem major_closed_to_open_variant :
    let old : Env := ⟨[("V", .variant true [.bare "A"])]⟩
    let new : Env := ⟨[("V", .variant false [.bare "A"])]⟩
    let v : Value := .variant "B" []
    decOk new (.ref "V") v = true ∧ decOk old (.ref "V") v = false := by
  decide

/-- Making an optional field required breaks `newer_decodes_older`. -/
theorem major_optional_to_required :
    let old : Env := ⟨[("R", .record false [.mk "a" true (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let v : Value := .record []
    ListedOnly old (.ref "R") v ∧ decOk old (.ref "R") v = true ∧ decOk new (.ref "R") v = false := by
  refine ⟨.intro rfl (.record .nil), by decide, by decide⟩

/-- Making a required field optional breaks `older_decodes_newer`. -/
theorem major_required_to_optional :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" true (.int .int)])]⟩
    let v : Value := .record []
    decOk new (.ref "R") v = true ∧ decOk old (.ref "R") v = false := by
  decide

/-- Removing a required field breaks `older_decodes_newer`. -/
theorem major_remove_required_field :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int), .mk "b" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let v : Value := .record [("a", .num "1")]
    decOk new (.ref "R") v = true ∧ decOk old (.ref "R") v = false := by
  decide

/-- Removing an optional field changes what `newer_decodes_older` decodes (drops the field). -/
theorem major_remove_optional_field :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int), .mk "b" true (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let v : Value := .record [("a", .num "1"), ("b", .num "2")]
    ListedOnly old (.ref "R") v ∧
      decode old (.ref "R") v = .ok (.record [("a", .int 1), ("b", .int 2)]) ∧
      decode new (.ref "R") v = .ok (.record [("a", .int 1)]) := by
  refine ⟨?_, by rfl, by rfl⟩
  exact .intro rfl (.record (.keep rfl (.intro rfl .int) (.keep rfl (.intro rfl .int) .nil)))

/-- Removing a tag from a variant breaks `newer_decodes_older` (closed: rejected; open: becomes `unknown`). -/
theorem major_remove_tag_closed :
    let old : Env := ⟨[("V", .variant true [.bare "A", .bare "B"])]⟩
    let new : Env := ⟨[("V", .variant true [.bare "A"])]⟩
    let v : Value := .variant "B" []
    ListedOnly old (.ref "V") v ∧ decOk old (.ref "V") v = true ∧ decOk new (.ref "V") v = false := by
  refine ⟨.intro rfl (.bare rfl), by decide, by decide⟩

/-- Removing a tag from an open variant changes the decoded value from `.case` to `.unknown`. -/
theorem major_remove_tag_open :
    let old : Env := ⟨[("V", .variant false [.bare "A", .bare "B"])]⟩
    let new : Env := ⟨[("V", .variant false [.bare "A"])]⟩
    let v : Value := .variant "B" []
    ListedOnly old (.ref "V") v ∧
      decode old (.ref "V") v = .ok (.case "B" []) ∧
      decode new (.ref "V") v = .ok (.unknown "B" []) := by
  refine ⟨.intro rfl (.bare rfl), by rfl, by rfl⟩

/-- Changing a field's type breaks both `newer_decodes_older` and `older_decodes_newer`. -/
theorem major_change_field_type :
    let old : Env := ⟨[("R", .record false [.mk "a" false (.int .int)])]⟩
    let new : Env := ⟨[("R", .record false [.mk "a" false .string])]⟩
    let vOld : Value := .record [("a", .num "1")]
    let vNew : Value := .record [("a", .str "hi")]
    ListedOnly old (.ref "R") vOld ∧
      decOk old (.ref "R") vOld = true ∧ decOk new (.ref "R") vOld = false ∧
      decOk new (.ref "R") vNew = true ∧ decOk old (.ref "R") vNew = false := by
  refine ⟨.intro rfl (.record (.keep rfl (.intro rfl .int) .nil)), by decide, by decide, by decide, by decide⟩

/-- Changing a tag's payload breaks both `newer_decodes_older` and `older_decodes_newer`. -/
theorem major_change_tag_payload :
    let old : Env := ⟨[("V", .variant false [.positional "A" [.int .int]])]⟩
    let new : Env := ⟨[("V", .variant false [.positional "A" [.string]])]⟩
    let vOld : Value := .variant "A" [.num "1"]
    let vNew : Value := .variant "A" [.str "hi"]
    ListedOnly old (.ref "V") vOld ∧
      decOk old (.ref "V") vOld = true ∧ decOk new (.ref "V") vOld = false ∧
      decOk new (.ref "V") vNew = true ∧ decOk old (.ref "V") vNew = false := by
  refine ⟨.intro rfl (.positional rfl (.cons (.intro rfl .int) .nil)), by decide, by decide, by decide, by decide⟩

end MajorCounterexamples

/-! ## Decidable, verified SemVer checker (`checkMinor`, `classifyBump`) -/

mutual
/-- Executable check for `MinorTy env t t'`. -/
def checkMinorTy (env : Env) : Ty → Ty → Bool
  | .string, .string => true
  | .bytes, .bytes => true
  | .int k, .int k' => k == k'
  | .float k, .float k' => k == k'
  | .decimal, .decimal => true
  | .any, .any => true
  | .time k, .time k' => k == k'
  | .uuid, .uuid => true
  | .ref n, .ref n' => n == n' && (env.lookup n).isSome
  | .secret t, .secret t' => checkMinorTy env t t'
  | .array t, .array t' => checkMinorTy env t t'
  | .map t, .map t' => checkMinorTy env t t'
  | .record cl fs, .record cl' fs' => cl == cl' && checkMinorFields env cl fs fs'
  | .variant cl cs, .variant cl' cs' =>
    cl == cl' && checkMinorCases env cl cs cs' &&
      ((maybeOf? (.variant cl cs)).isNone || Case.beqs cs' cs)
  | _, _ => false

def checkMinorTys (env : Env) : List Ty → List Ty → Bool
  | [], [] => true
  | t :: ts, t' :: ts' => checkMinorTy env t t' && checkMinorTys env ts ts'
  | _, _ => false

def checkMinorFields (env : Env) (cl : Bool) : List Field → List Field → Bool
  | [], [] => true
  | [], .mk _ o _ :: fs' => !cl && o && checkMinorFields env cl [] fs'
  | .mk k o t :: fs, .mk k' o' t' :: fs' =>
    if k == k' then o == o' && checkMinorTy env t t' && checkMinorFields env cl fs fs'
    else !cl && o' && !(k :: fs.map Field.key).contains k' && checkMinorFields env cl (.mk k o t :: fs) fs'
  | _ :: _, [] => false

def checkMinorCase (env : Env) : Case → Case → Bool
  | .bare t, .bare t' => t == t'
  | .record t cl fs, .record t' cl' fs' => t == t' && cl == cl' && checkMinorFields env cl fs fs'
  | .positional t ts, .positional t' ts' => t == t' && checkMinorTys env ts ts'
  | .named t a, .named t' a' => t == t' && checkMinorTy env a a'
  | _, _ => false

def checkMinorCases (env : Env) (cl : Bool) : List Case → List Case → Bool
  | [], [] => true
  | [], c' :: cs' => !cl && isTag c'.tag.toList && checkMinorCases env cl [] cs'
  | c :: cs, c' :: cs' =>
    if c.tag == c'.tag then checkMinorCase env c c' && checkMinorCases env cl cs cs'
    else !cl && isTag c'.tag.toList && !(c.tag :: cs.map Case.tag).contains c'.tag &&
      checkMinorCases env cl (c :: cs) cs'
  | _ :: _, [] => false
end

mutual
theorem checkMinorTy_sound {env : Env} : ∀ {t t' : Ty}, checkMinorTy env t t' = true → MinorTy env t t'
  | .string, .string, _ => .string
  | .bytes, .bytes, _ => .bytes
  | .int k, .int k', h => by simp [checkMinorTy] at h; subst h; exact .int k
  | .float k, .float k', h => by simp [checkMinorTy] at h; subst h; exact .float k
  | .decimal, .decimal, _ => .decimal
  | .any, .any, _ => .any
  | .time k, .time k', h => by simp [checkMinorTy] at h; subst h; exact .time k
  | .uuid, .uuid, _ => .uuid
  | .ref n, .ref n', h => by
    simp [checkMinorTy] at h
    obtain ⟨rfl, hl⟩ := h
    exact .ref hl
  | .secret t, .secret t', h => by simp only [checkMinorTy] at h; exact .secret (checkMinorTy_sound h)
  | .array t, .array t', h => by simp only [checkMinorTy] at h; exact .array (checkMinorTy_sound h)
  | .map t, .map t', h => by simp only [checkMinorTy] at h; exact .map (checkMinorTy_sound h)
  | .record cl fs, .record cl' fs', h => by
    simp only [checkMinorTy, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, hf⟩ := h
    exact .record (checkMinorFields_sound hf)
  | .variant cl cs, .variant cl' cs', h => by
    simp only [checkMinorTy, Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at h
    obtain ⟨⟨rfl, hc⟩, hm⟩ := h
    refine .variant (checkMinorCases_sound hc) ?_
    rcases hm with hm | hm
    · exact .inl (Option.isNone_iff_eq_none.mp hm)
    · exact .inr (Case.beqs_eq cs' cs hm)
  | .string, .bytes, h | .string, .int _, h | .string, .float _, h | .string, .decimal, h
  | .string, .any, h | .string, .time _, h | .string, .uuid, h | .string, .ref _, h | .string, .secret _, h
  | .string, .array _, h | .string, .map _, h | .string, .record _ _, h | .string, .variant _ _, h
  | .bytes, .string, h | .bytes, .int _, h | .bytes, .float _, h | .bytes, .decimal, h
  | .bytes, .any, h | .bytes, .time _, h | .bytes, .uuid, h | .bytes, .ref _, h | .bytes, .secret _, h
  | .bytes, .array _, h | .bytes, .map _, h | .bytes, .record _ _, h | .bytes, .variant _ _, h
  | .int _, .string, h | .int _, .bytes, h | .int _, .float _, h | .int _, .decimal, h
  | .int _, .any, h | .int _, .time _, h | .int _, .uuid, h | .int _, .ref _, h | .int _, .secret _, h
  | .int _, .array _, h | .int _, .map _, h | .int _, .record _ _, h | .int _, .variant _ _, h
  | .float _, .string, h | .float _, .bytes, h | .float _, .int _, h | .float _, .decimal, h
  | .float _, .any, h | .float _, .time _, h | .float _, .uuid, h | .float _, .ref _, h | .float _, .secret _, h
  | .float _, .array _, h | .float _, .map _, h | .float _, .record _ _, h | .float _, .variant _ _, h
  | .decimal, .string, h | .decimal, .bytes, h | .decimal, .int _, h | .decimal, .float _, h
  | .decimal, .any, h | .decimal, .time _, h | .decimal, .uuid, h | .decimal, .ref _, h | .decimal, .secret _, h
  | .decimal, .array _, h | .decimal, .map _, h | .decimal, .record _ _, h | .decimal, .variant _ _, h
  | .any, .string, h | .any, .bytes, h | .any, .int _, h | .any, .float _, h
  | .any, .decimal, h | .any, .time _, h | .any, .uuid, h | .any, .ref _, h | .any, .secret _, h
  | .any, .array _, h | .any, .map _, h | .any, .record _ _, h | .any, .variant _ _, h
  | .time _, .string, h | .time _, .bytes, h | .time _, .int _, h | .time _, .float _, h
  | .time _, .decimal, h | .time _, .any, h | .time _, .uuid, h | .time _, .ref _, h | .time _, .secret _, h
  | .time _, .array _, h | .time _, .map _, h | .time _, .record _ _, h | .time _, .variant _ _, h
  | .uuid, .string, h | .uuid, .bytes, h | .uuid, .int _, h | .uuid, .float _, h
  | .uuid, .decimal, h | .uuid, .any, h | .uuid, .time _, h | .uuid, .ref _, h | .uuid, .secret _, h
  | .uuid, .array _, h | .uuid, .map _, h | .uuid, .record _ _, h | .uuid, .variant _ _, h
  | .ref _, .string, h | .ref _, .bytes, h | .ref _, .int _, h | .ref _, .float _, h
  | .ref _, .decimal, h | .ref _, .any, h | .ref _, .time _, h | .ref _, .uuid, h | .ref _, .secret _, h
  | .ref _, .array _, h | .ref _, .map _, h | .ref _, .record _ _, h | .ref _, .variant _ _, h
  | .secret _, .string, h | .secret _, .bytes, h | .secret _, .int _, h | .secret _, .float _, h
  | .secret _, .decimal, h | .secret _, .any, h | .secret _, .time _, h | .secret _, .uuid, h | .secret _, .ref _, h
  | .secret _, .array _, h | .secret _, .map _, h | .secret _, .record _ _, h | .secret _, .variant _ _, h
  | .array _, .string, h | .array _, .bytes, h | .array _, .int _, h | .array _, .float _, h
  | .array _, .decimal, h | .array _, .any, h | .array _, .time _, h | .array _, .uuid, h | .array _, .ref _, h
  | .array _, .secret _, h | .array _, .map _, h | .array _, .record _ _, h | .array _, .variant _ _, h
  | .map _, .string, h | .map _, .bytes, h | .map _, .int _, h | .map _, .float _, h
  | .map _, .decimal, h | .map _, .any, h | .map _, .time _, h | .map _, .uuid, h | .map _, .ref _, h
  | .map _, .secret _, h | .map _, .array _, h | .map _, .record _ _, h | .map _, .variant _ _, h
  | .record _ _, .string, h | .record _ _, .bytes, h | .record _ _, .int _, h | .record _ _, .float _, h
  | .record _ _, .decimal, h | .record _ _, .any, h | .record _ _, .time _, h | .record _ _, .uuid, h | .record _ _, .ref _, h
  | .record _ _, .secret _, h | .record _ _, .array _, h | .record _ _, .map _, h | .record _ _, .variant _ _, h
  | .variant _ _, .string, h | .variant _ _, .bytes, h | .variant _ _, .int _, h | .variant _ _, .float _, h
  | .variant _ _, .decimal, h | .variant _ _, .any, h | .variant _ _, .time _, h | .variant _ _, .uuid, h | .variant _ _, .ref _, h
  | .variant _ _, .secret _, h | .variant _ _, .array _, h | .variant _ _, .map _, h | .variant _ _, .record _ _, h =>
    by simp [checkMinorTy] at h

theorem checkMinorTys_sound {env : Env} : ∀ {ts ts' : List Ty}, checkMinorTys env ts ts' = true → MinorTys env ts ts'
  | [], [], _ => .nil
  | t :: ts, t' :: ts', h => by
    simp only [checkMinorTys, Bool.and_eq_true] at h
    exact .cons (checkMinorTy_sound h.1) (checkMinorTys_sound h.2)
  | [], _ :: _, h | _ :: _, [], h => by simp [checkMinorTys] at h

theorem checkMinorFields_sound {env : Env} :
    ∀ {cl : Bool} {fs fs' : List Field}, checkMinorFields env cl fs fs' = true → MinorFields env cl fs fs'
  | _, [], [], _ => .nil
  | cl, [], .mk k o t :: fs', h => by
    simp only [checkMinorFields, Bool.and_eq_true, Bool.not_eq_true'] at h
    obtain ⟨⟨hcl, ho⟩, hr⟩ := h
    subst hcl; subst ho
    exact .add (checkMinorFields_sound hr) (by simp)
  | cl, .mk k o t :: fs, .mk k' o' t' :: fs', h => by
    simp only [checkMinorFields] at h
    split at h
    · next hk =>
      simp only [beq_iff_eq] at hk; subst hk
      simp only [Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨⟨rfl, ht⟩, hr⟩ := h
      exact .cons (checkMinorTy_sound ht) (checkMinorFields_sound hr)
    · simp only [Bool.and_eq_true, Bool.not_eq_true'] at h
      obtain ⟨⟨⟨hcl, ho'⟩, hnm⟩, hr⟩ := h
      subst hcl; subst ho'
      have hnot : k' ∉ (Field.mk k o t :: fs).map Field.key := by
        intro hm
        have hc : (k :: fs.map Field.key).contains k' = true := List.contains_iff_mem.mpr (by simpa [Field.key] using hm)
        rw [hc] at hnm; cases hnm
      exact .add (checkMinorFields_sound hr) hnot
  | _, _ :: _, [], h => by simp [checkMinorFields] at h

theorem checkMinorCase_sound {env : Env} : ∀ {c c' : Case}, checkMinorCase env c c' = true → MinorCase env c c'
  | .bare t, .bare t', h => by simp [checkMinorCase] at h; subst h; exact .bare
  | .record t cl fs, .record t' cl' fs', h => by
    simp only [checkMinorCase, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨⟨rfl, rfl⟩, hf⟩ := h
    exact .record (checkMinorFields_sound hf)
  | .positional t ts, .positional t' ts', h => by
    simp only [checkMinorCase, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, hts⟩ := h
    exact .positional (checkMinorTys_sound hts)
  | .named t a, .named t' a', h => by
    simp only [checkMinorCase, Bool.and_eq_true, beq_iff_eq] at h
    obtain ⟨rfl, ha⟩ := h
    exact .named (checkMinorTy_sound ha)
  | .bare _, .record _ _ _, h | .bare _, .positional _ _, h | .bare _, .named _ _, h
  | .record _ _ _, .bare _, h | .record _ _ _, .positional _ _, h | .record _ _ _, .named _ _, h
  | .positional _ _, .bare _, h | .positional _ _, .record _ _ _, h | .positional _ _, .named _ _, h
  | .named _ _, .bare _, h | .named _ _, .record _ _ _, h | .named _ _, .positional _ _, h =>
    by simp [checkMinorCase] at h

theorem checkMinorCases_sound {env : Env} :
    ∀ {cl : Bool} {cs cs' : List Case}, checkMinorCases env cl cs cs' = true → MinorCases env cl cs cs'
  | _, [], [], _ => .nil
  | cl, [], c' :: cs', h => by
    simp only [checkMinorCases, Bool.and_eq_true, Bool.not_eq_true'] at h
    obtain ⟨⟨hcl, htag⟩, hr⟩ := h
    subst hcl
    exact .add (checkMinorCases_sound hr) (by simp) htag
  | cl, c :: cs, c' :: cs', h => by
    simp only [checkMinorCases] at h
    split at h
    · simp only [Bool.and_eq_true] at h
      exact .cons (checkMinorCase_sound h.1) (checkMinorCases_sound h.2)
    · simp only [Bool.and_eq_true, Bool.not_eq_true'] at h
      obtain ⟨⟨⟨hcl, htag⟩, hnm⟩, hr⟩ := h
      subst hcl
      have hnot : c'.tag ∉ (c :: cs).map Case.tag := by
        intro hm
        have hc : (c.tag :: cs.map Case.tag).contains c'.tag = true := List.contains_iff_mem.mpr (by simpa using hm)
        rw [hc] at hnm; cases hnm
      exact .add (checkMinorCases_sound hr) hnot htag
  | _, _ :: _, [], h => by simp [checkMinorCases] at h
end

/-- Executable, decidable checker for `Env.Minor old new` (spec §13.3). -/
def checkMinor (old new : Env) : Bool :=
  old.defs.all fun (n, t) =>
    match new.lookup n with
    | some t' => checkMinorTy old t t'
    | none => false

private theorem mem_of_lookup_eq_some {α β : Type} [BEq α] [LawfulBEq α] {l : List (α × β)} {k : α} {v : β}
    (h : l.lookup k = some v) : (k, v) ∈ l := by
  induction l with
  | nil => simp [List.lookup] at h
  | cons p ps ih =>
    rcases p with ⟨k', v'⟩
    simp only [List.lookup] at h
    split at h
    · next he =>
      simp only [beq_iff_eq] at he
      cases h; subst he; exact List.mem_cons_self ..
    · exact List.mem_cons_of_mem _ (ih h)

/--
**Soundness of `checkMinor`**: whenever `checkMinor old new = true`, `old.Minor new`
holds, so both `older_decodes_newer` and `newer_decodes_older` (as well as
`older_reads_newer` for schema-based JSON) follow automatically.
-/
theorem checkMinor_sound {old new : Env} (h : checkMinor old new = true) : old.Minor new := by
  intro n t hl
  have hmem : (n, t) ∈ old.defs := mem_of_lookup_eq_some hl
  have hall := List.all_eq_true.mp h (n, t) hmem
  cases hnew : new.lookup n with
  | none => simp [hnew] at hall
  | some t' =>
    simp only [hnew] at hall
    exact ⟨t', rfl, checkMinorTy_sound hall⟩

/-- The minimum SemVer bump required by a schema evolution (§13.3). -/
inductive SemVerBump where
  | patch
  | minor
  | major
  deriving Repr, DecidableEq, Inhabited

/-- Combine two SemVer bumps: the more breaking bump wins (`major > minor > patch`). -/
def SemVerBump.max : SemVerBump → SemVerBump → SemVerBump
  | .major, _ | _, .major => .major
  | .minor, _ | _, .minor => .minor
  | .patch, .patch => .patch

/-- Whether `old` and `new` define the exact same type names with identical definitions. -/
def checkSameTypes (old new : Env) : Bool :=
  old.defs.all (fun (n, t) => new.lookup n == some t) &&
  new.defs.all (fun (n, t) => old.lookup n == some t)

/--
Classify the minimum SemVer bump between two resolved schema environments (§13.3):
- `.patch`: `checkMinor` passes and every type definition is identical;
- `.minor`: `checkMinor` passes and new types, optional fields, or tags were added;
- `.major`: any breaking change.
-/
def classifyBump (old new : Env) : SemVerBump :=
  if checkMinor old new then
    if checkSameTypes old new then .patch else .minor
  else .major

/-- Any non-major classification guarantees `old.Minor new` (hence both minor compatibility theorems). -/
theorem classifyBump_minor_sound {old new : Env} (h : classifyBump old new ≠ .major) :
    old.Minor new := by
  unfold classifyBump at h
  split at h
  · next hm => exact checkMinor_sound hm
  · exact absurd rfl h

/-! ## Conservative rule-change classifier (`rules.md` §11)

Deciding language equivalence of two arbitrary rules with functions and integer
arithmetic is undecidable in general (`rules.md` §11). A decidable SemVer
checker therefore classifies rule changes conservatively:
- changes restricted to `by` source text, `otherwise` messages, or `ok`/`bad`
  examples leave the rule logic identical and are `.patch`;
- any change to a rule's clauses, binders, patterns, or condition expressions
  (or adding/removing a rule on an existing type) is `.major`.
-/

section RuleChange

private def listEq {α : Type} (eq : α → α → Bool) : List α → List α → Bool
  | [], [] => true
  | x :: xs, y :: ys => eq x y && listEq eq xs ys
  | _, _ => false

private def exprEq : RuleLang.Expr → RuleLang.Expr → Bool
  | .num a, .num b => a == b
  | .str a, .str b => a == b
  | .var a, .var b => a == b
  | .call f1 a1, .call f2 a2 => f1 == f2 && exprListEq a1 a2
  | .dflt x1 d1, .dflt x2 d2 => x1 == x2 && d1 == d2
  | .paren a, .paren b => exprEq a b
  | .neg a, .neg b => exprEq a b
  | .bin op1 a1 b1, .bin op2 a2 b2 => op1 == op2 && exprEq a1 a2 && exprEq b1 b2
  | .cmp op1 a1 b1, .cmp op2 a2 b2 => op1 == op2 && exprEq a1 a2 && exprEq b1 b2
  | .range a1 lo1 hi1, .range a2 lo2 hi2 => exprEq a1 a2 && exprEq lo1 lo2 && exprEq hi1 hi2
  | .set a1 l1, .set a2 l2 => exprEq a1 a2 && l1 == l2
  | .not a, .not b => exprEq a b
  | .and a1 b1, .and a2 b2 => exprEq a1 a2 && exprEq b1 b2
  | .or a1 b1, .or a2 b2 => exprEq a1 a2 && exprEq b1 b2
  | .ite c1 a1 b1, .ite c2 a2 b2 => exprEq c1 c2 && exprEq a1 a2 && exprEq b1 b2
  | _, _ => false
where
  exprListEq : List RuleLang.Expr → List RuleLang.Expr → Bool
    | [], [] => true
    | a :: as, b :: bs => exprEq a b && exprListEq as bs
    | _, _ => false

private def patEq : RuleLang.Pat → RuleLang.Pat → Bool
  | .lit a, .lit b => a == b
  | .range l1 h1, .range l2 h2 => l1 == l2 && h1 == h2
  | .name a, .name b => a == b
  | .group a, .group b => patEq a b
  | .seq a, .seq b => patListEq a b
  | .alt a, .alt b => patListEq a b
  | .opt a, .opt b => patEq a b
  | .star a, .star b => patEq a b
  | .count p1 l1 h1, .count p2 l2 h2 => patEq p1 p2 && l1 == l2 && h1 == h2
  | .cap x1 p1 r1, .cap x2 p2 r2 =>
    x1 == x2 && patEq p1 p2 &&
      match r1, r2 with
      | none, none => true
      | some (a1, b1), some (a2, b2) => exprEq a1 a2 && exprEq b1 b2
      | _, _ => false
  | _, _ => false
where
  patListEq : List RuleLang.Pat → List RuleLang.Pat → Bool
    | [], [] => true
    | a :: as, b :: bs => patEq a b && patListEq as bs
    | _, _ => false

private def condBodyEq : RuleLang.CondBody → RuleLang.CondBody → Bool
  | .is x1 p1, .is x2 p2 => x1 == x2 && patEq p1 p2
  | .expr e1, .expr e2 => exprEq e1 e2
  | _, _ => false

mutual
private def binderEq : RuleLang.Binder → RuleLang.Binder → Bool
  | .mk t1 s1, .mk t2 s2 => t1 == t2 && subListEq s1 s2

private def subEq : RuleLang.Sub → RuleLang.Sub → Bool
  | .skip, .skip => true
  | .name a, .name b => a == b
  | .bind a, .bind b => binderEq a b
  | _, _ => false

private def subListEq : List RuleLang.Sub → List RuleLang.Sub → Bool
  | [], [] => true
  | a :: as, b :: bs => subEq a b && subListEq as bs
  | _, _ => false
end

/-- Two rule clauses have the exact same logic, ignoring `otherwise` error messages. -/
def clauseLogicEq : RuleLang.Clause → RuleLang.Clause → Bool
  | .case b1 c1, .case b2 c2 => binderEq b1 b2 && listEq (fun a b => condBodyEq a.body b.body) c1 c2
  | .tag p1 _, .tag p2 _ => patEq p1 p2
  | _, _ => false

/-- Two rules have the exact same logic, ignoring `by` text, `otherwise` messages, and `ok`/`bad` examples. -/
def sameRuleLogic (r1 r2 : RuleLang.Rule) : Bool :=
  listEq clauseLogicEq r1.clauses r2.clauses

/--
Conservative SemVer classification of a rule change on an existing type (`rules.md` §11):
- identical rule logic (only messages, `by`, or examples changed) → `.patch`;
- any change to rule logic, or adding/removing a rule on an existing type → `.major`.
-/
def classifyRuleChange : Option RuleLang.Rule → Option RuleLang.Rule → SemVerBump
  | none, none => .patch
  | some r1, some r2 => if sameRuleLogic r1 r2 then .patch else .major
  | _, _ => .major

/--
Combined conservative SemVer classifier for a package with both schema types and
rules on its types (mapping type name → optional rule). Rules on newly added
types do not break existing types; any rule change on an existing type is checked
by `classifyRuleChange`.
-/
def classifyPackageBump (old new : Env) (oldRules newRules : String → Option RuleLang.Rule) : SemVerBump :=
  let schemaBump := classifyBump old new
  let rulesBump := old.defs.foldl (fun acc (n, _) => acc.max (classifyRuleChange (oldRules n) (newRules n))) .patch
  schemaBump.max rulesBump

/-- Any non-major package bump guarantees `old.Minor new`. -/
theorem classifyPackageBump_minor_sound {old new : Env} {oldRules newRules : String → Option RuleLang.Rule}
    (h : classifyPackageBump old new oldRules newRules ≠ .major) : old.Minor new := by
  unfold classifyPackageBump at h
  apply classifyBump_minor_sound
  intro hm
  rw [hm] at h
  exact h rfl

end RuleChange

/-! ## Executable unit tests (`#guard`) -/

private def envV1 : Env := ⟨[
  ("User", .record false [.mk "id" false (.int .int), .mk "name" false .string]),
  ("Event", .variant false [.bare "Created", .positional "Renamed" [.string]]),
  ("Color", .variant true [.bare "Red", .bare "Green"])
]⟩

private def envV1Minor : Env := ⟨[
  ("User", .record false [
    .mk "id" false (.int .int),
    .mk "email" true .string,
    .mk "name" false .string,
    .mk "bio" true .string
  ]),
  ("Event", .variant false [
    .bare "Created",
    .positional "Renamed" [.string],
    .record "Deleted" false [.mk "reason" true .string]
  ]),
  ("Color", .variant true [.bare "Red", .bare "Green"]),
  ("Audit", .record false [.mk "at" false .string])
]⟩

private def envV1ReqField : Env := ⟨[
  ("User", .record false [.mk "id" false (.int .int), .mk "name" false .string, .mk "age" false (.maybe (.int .int))]),
  ("Event", .variant false [.bare "Created", .positional "Renamed" [.string]]),
  ("Color", .variant true [.bare "Red", .bare "Green"])
]⟩

private def envV1ClosedTag : Env := ⟨[
  ("User", .record false [.mk "id" false (.int .int), .mk "name" false .string]),
  ("Event", .variant false [.bare "Created", .positional "Renamed" [.string]]),
  ("Color", .variant true [.bare "Red", .bare "Green", .bare "Blue"])
]⟩

private def envV1MadeClosed : Env := ⟨[
  ("User", .record true [.mk "id" false (.int .int), .mk "name" false .string]),
  ("Event", .variant false [.bare "Created", .positional "Renamed" [.string]]),
  ("Color", .variant true [.bare "Red", .bare "Green"])
]⟩

#guard checkMinor envV1 envV1 == true
#guard classifyBump envV1 envV1 == .patch
#guard checkMinor envV1 envV1Minor == true
#guard classifyBump envV1 envV1Minor == .minor
#guard checkMinor envV1 envV1ReqField == false
#guard classifyBump envV1 envV1ReqField == .major
#guard checkMinor envV1 envV1ClosedTag == false
#guard classifyBump envV1 envV1ClosedTag == .major
#guard checkMinor envV1 envV1MadeClosed == false
#guard classifyBump envV1 envV1MadeClosed == .major

-- Rule-change classifier: messages, `by`, and examples are `.patch`; logic changes are `.major`.
private def sampleRule1 : RuleLang.Rule :=
  { source := "spec v1"
    clauses := [.case (.mk "Code" [.name "s"]) [{ body := .is "s" (.lit "ok"), msg := some "old msg" }]]
    examples := [{ ok := true, value := .variant "Code" [.str "ok"] }] }

private def sampleRule1MsgOnly : RuleLang.Rule :=
  { source := "spec v1 revised"
    clauses := [.case (.mk "Code" [.name "s"]) [{ body := .is "s" (.lit "ok"), msg := some "clearer msg" }]]
    examples := [{ ok := true, value := .variant "Code" [.str "ok"] }, { ok := false, value := .variant "Code" [.str "no"] }] }

private def sampleRule2Logic : RuleLang.Rule :=
  { source := "spec v1"
    clauses := [.case (.mk "Code" [.name "s"]) [{ body := .is "s" (.lit "ok2"), msg := some "old msg" }]]
    examples := [] }

#guard classifyRuleChange (some sampleRule1) (some sampleRule1MsgOnly) == .patch
#guard classifyRuleChange (some sampleRule1) (some sampleRule2Logic) == .major
#guard classifyRuleChange none (some sampleRule1) == .major
#guard classifyRuleChange (some sampleRule1) none == .major
#guard classifyPackageBump envV1 envV1Minor (fun _ => some sampleRule1) (fun _ => some sampleRule1MsgOnly) == .minor
#guard classifyPackageBump envV1 envV1Minor (fun _ => some sampleRule1) (fun _ => some sampleRule2Logic) == .major

end Haus.Schema
