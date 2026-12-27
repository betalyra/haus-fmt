import Haus.Compiled.Proofs.Met
import Haus.Compiled.Proofs.Building

/-!
# Every schema that loads checks every value within the budget (core §9 item 8, §15; rules.md §7.4, §7.5)

`Schema.decode_within`: for each schema that `load` accepts, each of its
types and each value, decoding with every rule checked takes at most 101
steps for each value and 65 for each character of the input, and never ends
with `step-budget`.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-! ## The types -/

/-- **The types of a schema are as decoding relies on**, whatever its files are: nothing checks it. -/
theorem compileTypes_sound {units : Array SUnit} (hu : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {T : Types} {s s' : LoadSt TSt} (h0 : s.data = {}) (hs : s.cost ≤ loadBudget)
    (h : compileTypes units lenient s = .ok T s') : ∃ F, T.sound F = true := by
  unfold compileTypes at h
  obtain ⟨⟨T', S⟩, t, h1, h⟩ := bind_ok h
  obtain ⟨⟨⟨R, F, defs, st, st', closed, shapes, he, hl, _⟩, _⟩, _⟩ := (buildTypes_runs hu lenient h0 hs).ok h1
  dsimp only at h he
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨rfl, _⟩ := pure_ok h
  exact ⟨S, he ▸ hl.sound⟩

/-- A type of the entry file that a value can be decoded with is a place. -/
theorem Types.closed_at {T : Types} {F : Array Follow} (h : T.sound F = true) {k : Nat} (hk : k < T.defs.size) (hc : T.closed[k]! ≠ 0) :
    T.isAt ⟨T.defs[k]!.root, T.closed[k]! - 1⟩ = true := by
  unfold Types.sound at h
  rw [Bool.and_eq_true] at h
  have := List.all_eq_true.mp h.2 k (List.mem_range.mpr hk)
  rw [Bool.or_eq_true] at this
  rcases this with h | h
  · exact absurd (by simpa using h) hc
  · exact h

/-! ## Every reader counts -/

/-- The types that a name's place leads through take the steps that `totalSteps` adds. -/
theorem leads_total {T : Types} {own : Own} {uuid : Nat} {n : Nat} {p : List Nat} {through : List (Option Nat)} {x : Kind × Option Iv × Bool}
    (h : NameAt T n p through x) : ∃ s, Leads T (fun e p => own.getD (e, p) 0) uuid n p s ∧ ∀ k, totalSteps.go own uuid through p k = k + s := by
  induction h with
  | here _ => exact ⟨0, .here _, fun k => rfl⟩
  | uuid h => exact ⟨uuid, .uuid h, fun k => rfl⟩
  | @into n e i closed ms cases index path through x h1 h2 h3 h4 h5 _ ih =>
    obtain ⟨s, g1, g2⟩ := ih
    refine ⟨_, .into h1 h2 h3 h4 h5 g1, fun k => ?_⟩
    simp only [totalSteps.go, List.drop_succ_cons, List.drop_zero]
    rw [g2]; omega

/-- Where no binder leads into `std/uuid`'s `Uuid`, its steps are none. -/
theorem total_noUuid {own : Own} {u u' : Nat} : ∀ (through : List (Option Nat)) (p : List Nat) (k : Nat), through.contains none = false →
    totalSteps.go own u through p k = totalSteps.go own u' through p k := by
  intro through
  induction through with
  | nil => intro p k _; rfl
  | cons t ts ih =>
    intro p k h
    rw [List.contains_cons, Bool.or_eq_false_iff] at h
    cases t with
    | none => simp at h
    | some e => simp only [totalSteps.go]; exact ih _ _ h.2

theorem stepsOk_ok {T : Types} {own : Own} {u : Nat} {r : TRule} {off : Nat} {t t' : LoadSt FileSt} {x : Unit}
    (h : stepsOk T own (if r.args.any (·.through.contains none) then u else 0) r off t = .ok x t') : ∀ a ∈ r.args, totalSteps own u a ≤ maxSteps := by
  unfold stepsOk at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  rw [← Array.forIn_toList] at h1
  have key := forIn_mem (Inv := fun pre (_ : PUnit) (_ : LoadSt FileSt) => ∀ a ∈ pre, totalSteps own (if r.args.any (·.through.contains none) then u else 0) a ≤ maxSteps)
    (fun pre a _ b s x s' hi hr => by
      obtain ⟨_, s1, _, hr⟩ := bind_ok hr
      have ha : totalSteps own (if r.args.any (·.through.contains none) then u else 0) a ≤ maxSteps := by
        by_cases hc : totalSteps own (if r.args.any (·.through.contains none) then u else 0) a > maxSteps
        · rw [ite_eq_left hc] at hr; obtain ⟨_, _, hr, _⟩ := bind_ok hr; cases hr
        · omega
      obtain ⟨rfl, _⟩ := pure_ok (tooLarge_ite hr)
      refine ⟨_, rfl, fun y hy => ?_⟩
      rcases List.mem_append.mp hy with hy | hy
      · exact hi y hy
      · rw [List.mem_singleton.mp hy]; exact ha) (by simp) h1
  intro a ha
  have h3 := key a (Array.mem_toList_iff.mpr ha)
  split at h3
  · exact h3
  · next hn =>
    have : a.through.contains none = false := by
      cases hc : a.through.contains none with
      | false => rfl
      | true => exact absurd (Array.any_eq_true'.mpr ⟨a, ha, hc⟩) hn
    unfold totalSteps at h3 ⊢
    rw [total_noUuid _ _ _ this]; exact h3

/-! ## A rule that has loaded -/

/-- What is known of the rule `r` of the definition `d`: `RulesOk` for one rule. -/
structure RuleOk (T : Types) (own : Nat → List Nat → Nat) (uuid d : Nat) (r : TRule) : Prop where
  root : ∃ closed ms, T.nodes[T.defs[d]!.root]! = .variant closed ms
  cost : ∀ tag xs, ∃ res n, Gives (r.check tag xs) res n ∧ n ≤ maxCaseOps + maxSteps * tag.length + r.reads tag xs
  args : ∀ a ∈ r.args, ∃ cc i p s, T.case? d a.tag = some cc ∧ a.path = i :: p ∧ i < cc.args.size ∧ Leads T own uuid cc.args[i]! p s ∧ a.steps + s ≤ maxSteps
  once : ∀ tag, ((r.args.toList.filter (·.tag == tag)).map (·.path)).Nodup
  own : ∀ a ∈ r.args, a.steps ≤ own d a.path

theorem RuleParts.ok {D : FileSt} {env : Env} {callN : String → List Inl → Inl} {T : Types} {r : Rule} {R : TRule} (h : RuleParts D env callN T R.d r R)
    (hsets : ∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) {own : Own} {uuid : Nat} (hown : Covered own R)
    (htot : ∀ a ∈ R.args, totalSteps own uuid a ≤ maxSteps) : RuleOk T (fun e p => own.getD (e, p) 0) uuid R.d R := by
  obtain ⟨h1, h2⟩ := h.args
  refine ⟨h.root, fun tag xs => ?_, fun a ha => ?_, h2, hown⟩
  · obtain ⟨res, n, g1, g2⟩ := h.cost hsets tag xs
    have := h.ops_le
    exact ⟨res, n, g1, by omega⟩
  obtain ⟨cc, i, p, x, g1, g2, g3, g4⟩ := h1 a ha
  obtain ⟨s, g5, g6⟩ := leads_total (own := own) (uuid := uuid) g4
  have g7 := htot a ha
  unfold totalSteps at g7
  rw [g2, List.drop_succ_cons, List.drop_zero, g6] at g7
  exact ⟨cc, i, p, s, g1, g2, g3, g5, g7⟩

/-- The sums of `ArgSteps.total` change nothing that is checked. -/
theorem RuleOk.total {T : Types} {own : Nat → List Nat → Nat} {uuid d : Nat} {r : TRule} (h : RuleOk T own uuid d r) {f : ArgSteps → ArgSteps}
    (hf : ∀ a, (f a).tag = a.tag ∧ (f a).path = a.path ∧ (f a).steps = a.steps) : RuleOk T own uuid d { r with args := r.args.map f } := by
  have hfil : ∀ tag, (r.args.map f).toList.filter (·.tag == tag) = (r.args.toList.filter (·.tag == tag)).map f := by
    intro tag
    rw [Array.toList_map, List.filter_map]
    congr 1
    exact List.filter_congr fun a _ => by simp only [Function.comp_apply, (hf a).1]
  refine ⟨h.root, fun tag xs => ?_, fun a ha => ?_, fun tag => ?_, fun a ha => ?_⟩
  · obtain ⟨res, n, h1, h2⟩ := h.cost tag xs
    refine ⟨res, n, h1, ?_⟩
    have : TRule.reads { r with args := r.args.map f } tag xs = r.reads tag xs := by
      unfold TRule.reads
      dsimp only
      rw [hfil, List.map_map]
      congr 1
      exact List.map_congr_left fun a _ => by simp only [Function.comp_apply, (hf a).2.1, (hf a).2.2]
    rw [this]; exact h2
  · obtain ⟨b, hb, rfl⟩ := Array.mem_map.mp ha
    obtain ⟨h1, h2, h3⟩ := hf b
    rw [h1, h2, h3]; exact h.args b hb
  · dsimp only
    rw [hfil, List.map_map]
    have := h.once tag
    rwa [show (fun a : ArgSteps => a.path) ∘ f = (fun a : ArgSteps => a.path) from funext fun a => (hf a).2.1]
  · obtain ⟨b, hb, rfl⟩ := Array.mem_map.mp ha
    rw [(hf b).2.1, (hf b).2.2]; exact h.own b hb

/-! ## The standard modules -/

theorem typedAt_text {x : String} : ∀ (i : Nat) (p : List Nat), typedChars (typedAt (([Typed.str x] : List Typed).toArray.getD i default) p) =
    if (i :: p) = [0] then x.length else 0 := by
  intro i p
  cases i with
  | zero =>
    cases p with
    | nil => rfl
    | cons j q => rw [ite_eq_right (by simp)]; exact typedAt_default q
  | succ i => rw [ite_eq_right (by simp)]; simpa using typedAt_default p

/-- A rule on one string reads it as often as its clause says for the first argument. -/
theorem RuleOk.text {T : Types} {own : Nat → List Nat → Nat} {uuid d : Nat} {r : TRule} (h : RuleOk T own uuid d r) (tag x : String) :
    r.reads tag [.str x] ≤ r.stepsAt tag [0] * x.length := by
  unfold TRule.reads TRule.stepsAt
  have hp : ∀ a ∈ r.args.toList, charsAt [.str x] a.path = if a.path = [0] then x.length else 0 := by
    intro a ha
    obtain ⟨_, i, p, _, _, h2, _⟩ := h.args a (Array.mem_toList_iff.mp ha)
    rw [h2]; exact typedAt_text i p
  generalize r.args.toList = l at hp
  induction l with
  | nil => simp
  | cons a l ih =>
    have ih := ih fun b hb => hp b (List.mem_cons_of_mem _ hb)
    have ha := hp a List.mem_cons_self
    by_cases ht : (a.tag == tag) = true
    · rw [List.filter_cons_of_pos (by exact ht), List.map_cons, List.sum_cons, ha, List.filter_cons]
      by_cases h0 : a.path = [0]
      · rw [ite_eq_left h0, ite_eq_left (by simp [ht, h0]), List.map_cons, List.sum_cons, Nat.add_mul]; omega
      · rw [ite_eq_right h0, ite_eq_right (by simp [h0])]; omega
    · rw [List.filter_cons_of_neg (by simpa using ht), List.filter_cons_of_neg (by simp [show (a.tag == tag) = false by simpa using ht])]
      exact ih

theorem RuleOk.steps_le {T : Types} {own : Nat → List Nat → Nat} {uuid d : Nat} {r : TRule} (h : RuleOk T own uuid d r) (tag : String) (p : List Nat) :
    r.stepsAt tag p ≤ maxSteps := by
  by_cases hz : r.stepsAt tag p = 0
  · omega
  · obtain ⟨a, h1, _, _, h2⟩ := stepsAt_eq (h.once tag) hz
    obtain ⟨_, _, _, s, _, _, _, _, h3⟩ := h.args a h1
    omega

/-- What is asked of the standard modules' rules: that they keep to their steps, as those of any schema do. -/
structure StdOk (std : StdRules) : Prop where
  time : ∀ (n : String) (r : TRule), std.time[n]? = some r → ∀ x : String, ∃ res k, Gives (r.check n [.str x]) res k ∧ k ≤ maxCaseOps + maxSteps * n.length + maxSteps * x.length
  uuid : ∀ r : TRule, std.uuid = some r → ∀ x : String, ∃ res k, Gives (r.check "Uuid" [.str x]) res k ∧
    k ≤ maxCaseOps + maxSteps * "Uuid".length + uuidSteps (Thunk.pure std) * x.length
  uuidLe : uuidSteps (Thunk.pure std) ≤ maxSteps

theorem uuidSteps_eq (std : Thunk StdRules) : uuidSteps (Thunk.pure std.get) = uuidSteps std := rfl

theorem max_steps : ∀ (l : List ArgSteps) (n : Nat), n ≤ l.foldl (fun n a => max n a.steps) n ∧ (∀ a ∈ l, a.steps ≤ l.foldl (fun n a => max n a.steps) n) ∧
    ∀ B, n ≤ B → (∀ a ∈ l, a.steps ≤ B) → l.foldl (fun n a => max n a.steps) n ≤ B := by
  intro l
  induction l with
  | nil => intro n; exact ⟨Nat.le_refl _, by simp, fun _ h _ => h⟩
  | cons a l ih =>
    intro n
    obtain ⟨h1, h2, h3⟩ := ih (max n a.steps)
    rw [List.foldl_cons]
    refine ⟨by omega, fun b hb => ?_, fun B hn hB => h3 B (Nat.max_le.mpr ⟨hn, hB a List.mem_cons_self⟩) fun b hb => hB b (List.mem_cons_of_mem _ hb)⟩
    rcases List.mem_cons.mp hb with rfl | hb
    · omega
    · exact h2 b hb

/-- Rules of loaded schemas will do for the standard modules. -/
theorem StdOk.of {std : StdRules} (ht : ∀ (n : String) (r : TRule), std.time[n]? = some r → ∃ T own uuid d, RuleOk T own uuid d r)
    (hu : ∀ r, std.uuid = some r → ∃ T own uuid d, RuleOk T own uuid d r) : StdOk std := by
  refine ⟨fun n r h x => ?_, fun r h x => ?_, ?_⟩
  · obtain ⟨T, own, uuid, d, hr⟩ := ht n r h
    obtain ⟨res, k, h1, h2⟩ := hr.cost n [.str x]
    have h3 := hr.text n x
    have h4 := Nat.mul_le_mul_right x.length (hr.steps_le n [0])
    exact ⟨res, k, h1, by omega⟩
  · obtain ⟨T, own, uuid, d, hr⟩ := hu r h
    obtain ⟨res, k, h1, h2⟩ := hr.cost "Uuid" [.str x]
    have h3 := hr.text "Uuid" x
    have h4 : r.stepsAt "Uuid" [0] ≤ uuidSteps (Thunk.pure std) := by
      by_cases hz : r.stepsAt "Uuid" [0] = 0
      · omega
      · obtain ⟨a, g1, _, _, g2⟩ := stepsAt_eq (hr.once "Uuid") hz
        have := (max_steps r.args.toList 0).2.1 a (Array.mem_toList_iff.mpr g1)
        rw [Array.foldl_toList] at this
        rw [g2]
        unfold uuidSteps
        rw [show (Thunk.pure std).get = std from rfl, h]; exact this
    have h5 := Nat.mul_le_mul_right x.length h4
    exact ⟨res, k, h1, by omega⟩
  · unfold uuidSteps
    rw [show (Thunk.pure std).get = std from rfl]
    cases h : std.uuid with
    | none => exact Nat.zero_le _
    | some r =>
      obtain ⟨T, own, uuid, d, hr⟩ := hu r h
      have := (max_steps r.args.toList 0).2.2 maxSteps (Nat.zero_le _) fun a ha => by
        obtain ⟨_, _, _, s, _, _, _, _, h3⟩ := hr.args a (Array.mem_toList_iff.mp ha); omega
      rw [Array.foldl_toList] at this; exact this

/-! ## A schema -/

theorem building_ok {σ τ α : Type} {d : τ} {x : M τ α} {r : α × τ} {s s' : LoadSt σ} (h : building d x s = .ok r s') :
    ∃ t t', t.data = d ∧ x t = .ok r.1 t' := by
  unfold building at h
  dsimp only at h
  split at h
  · next a t he => cases h; exact ⟨_, _, rfl, he⟩
  · cases h

theorem map_ok {σ α β : Type} {f : α → β} {x : M σ α} {r : β} {s s' : LoadSt σ} (h : (f <$> x) s = .ok r s') : ∃ a, x s = .ok a s' ∧ f a = r := by
  simp only [Functor.map, EStateM.map] at h
  split at h
  · next a t he => cases h; exact ⟨a, he, rfl⟩
  · cases h

/-- What a rule of a schema is before all files are read. -/
def Loaded (T : Types) (own : Own) (r : TRule) : Prop :=
  Covered own r ∧ ∃ (D : FileSt) (env : Env) (callN : String → List Inl → Inl) (r0 : Rule), RuleParts D env callN T r.d r0 r ∧
    ∀ (i : Nat) S, D.psets[i]? = some S → r.sets[i]? = some S

theorem Loaded.grow {T : Types} {own own' : Own} {r : TRule} (h : Loaded T own r) (hl : OwnLe own own') : Loaded T own' r :=
  ⟨fun a ha => Nat.le_trans (h.1 a ha) (hl _), h.2⟩

/-- **The types of a schema that has loaded are places that lead to places**, for files that the parser gives: there is no check of it, it holds (`buildTypes_runs`). -/
theorem loadUnits_sound {std : Thunk StdRules} {units : Array SUnit} (hu : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {S : Compiled.Schema} {s s' : LoadSt Unit} (hs : s.cost ≤ loadBudget)
    (h : loadUnits std units lenient s = .ok S s') : ∃ F, S.types.sound F = true := by
  unfold loadUnits at h
  obtain ⟨⟨T, _⟩, _, h1, h⟩ := bind_ok h
  have hsound : ∃ F, T.sound F = true := by
    unfold building at h1
    dsimp only at h1
    split at h1
    · next a t he => cases h1; exact compileTypes_sound hu rfl hs he
    · cases h1
  dsimp only at h
  obtain ⟨ids, _, _, h⟩ := bind_ok h
  obtain ⟨⟨rules, all, pats, own⟩, t1, _, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨_, t2, _, h⟩ := bind_ok h
  obtain ⟨st, _, _, h⟩ := bind_ok h
  obtain ⟨rfl, _⟩ := pure_ok h
  exact hsound

/-- **What the rules of a schema that has loaded are**: each keeps to its steps, all that read one text to 64. -/
theorem loadUnits_ok {std : Thunk StdRules} {units : Array SUnit} {lenient : Bool} {S : Compiled.Schema} {s s' : LoadSt Unit}
    (h : loadUnits std units lenient s = .ok S s') :
    S.std = std ∧ ∃ own : Nat → List Nat → Nat, ∀ (d : Nat) r, S.rules[d]? = some r → RuleOk S.types own (uuidSteps std) d r := by
  unfold loadUnits at h
  obtain ⟨⟨T, _⟩, _, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨ids, _, _, h⟩ := bind_ok h
  obtain ⟨⟨rules, all, pats, own⟩, t1, h2, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨_, t2, h3, h⟩ := bind_ok h
  obtain ⟨st, _, _, h⟩ := bind_ok h
  obtain ⟨rfl, _⟩ := pure_ok h
  refine ⟨rfl, fun e p => own.getD (e, p) 0, ?_⟩
  -- The rules of the files, one file after the other.
  have hrules : ∀ (d : Nat) (r : TRule), rules[d]? = some r → (r.d = d ∧ Loaded T own r) ∧ r ∈ all := by
    rw [← Array.forIn_toList] at h2
    exact forIn_mem (Inv := fun _ (st : Std.HashMap Nat TRule × Array TRule × Array (Array (String × Use)) × Own) (_ : LoadSt Unit) =>
      ∀ (d : Nat) (r : TRule), st.1[d]? = some r → (r.d = d ∧ Loaded T st.2.2.2 r) ∧ r ∈ st.2.1) (fun pre u _ st s x s' hi hr => by
        obtain ⟨⟨rs, ps, own'⟩, t, k1, hr⟩ := bind_ok hr
        obtain ⟨⟨a, b⟩, k2, k3⟩ := map_ok k1
        obtain ⟨u1, u2, k4, k5⟩ := building_ok k2
        dsimp only at k3 k5
        subst k3
        obtain ⟨g1, g2, g3⟩ := loadRules_parts k4 k5
        dsimp only at hr
        obtain ⟨rules', _, k6, hr⟩ := bind_ok hr
        obtain ⟨rfl, _⟩ := pure_ok hr
        refine ⟨_, rfl, ?_⟩
        rw [← Array.forIn_toList] at k6
        exact forIn_mem (Inv := fun _ (rules : Std.HashMap Nat TRule) (_ : LoadSt Unit) =>
          ∀ (d : Nat) (r : TRule), rules[d]? = some r → (r.d = d ∧ Loaded T own' r) ∧ r ∈ st.2.1 ++ rs) (fun pre r hr0 st s x s' hi hr => by
            obtain ⟨rfl, _⟩ := pure_ok hr
            refine ⟨_, rfl, fun d r' h => ?_⟩
            rw [Std.HashMap.getElem?_insert] at h
            split at h
            · next he =>
              cases h
              have hm := Array.mem_toList_iff.mp hr0
              obtain ⟨pre, _, r0, env, D, _, _, q1, q2⟩ := g3 r hm
              exact ⟨⟨by simpa using he, g2 r hm, D, env, _, r0, q2, q1⟩, Array.mem_append_right _ hm⟩
            · exact hi d r' h) (fun d r h => ⟨⟨(hi d r h).1.1, (hi d r h).1.2.grow g1⟩, Array.mem_append_left _ (hi d r h).2⟩) k6) (fun d r h => by simp at h) h2
  -- All readers of one text, once all are known.
  obtain ⟨_, _, _, h3⟩ := building_ok h3
  have htot : ∀ (d : Nat) (r : TRule), rules[d]? = some r → ∀ a ∈ r.args, totalSteps own (uuidSteps std) a ≤ maxSteps := by
    obtain ⟨_, _, h3, _⟩ := bind_ok h3
    rw [← Array.forIn_toList] at h3
    have key := forIn_mem (Inv := fun pre (_ : PUnit) (_ : LoadSt FileSt) => ∀ x ∈ pre, ∀ a ∈ (x : TRule).args, totalSteps own (uuidSteps std) a ≤ maxSteps)
      (fun pre x _ b s y s' hi hr => by
        obtain ⟨_, _, k1, hr⟩ := bind_ok hr
        obtain ⟨rfl, _⟩ := pure_ok hr
        refine ⟨_, rfl, fun z hz => ?_⟩
        rcases List.mem_append.mp hz with hz | hz
        · exact hi z hz
        · rw [List.mem_singleton.mp hz]; exact stepsOk_ok k1) (by simp) h3
    intro d r hr
    exact key r (Array.mem_toList_iff.mpr (hrules d r hr).2)
  intro d r hr
  dsimp only at hr
  rw [Std.HashMap.getElem?_map] at hr
  obtain ⟨r1, h4, rfl⟩ := Option.map_eq_some_iff.mp hr
  obtain ⟨⟨rfl, hown, D, env, callN, r0, h5, h6⟩, _⟩ := hrules d r1 h4
  have := h5.ok h6 hown (htot _ r1 h4)
  exact this.total fun a => by split <;> exact ⟨rfl, rfl, rfl⟩

/-- The rules a loaded schema checks are what decoding relies on, those of the standard modules given. -/
theorem Schema.rulesOk {std : Thunk StdRules} (hstd : StdOk std.get) {units : Array SUnit} {lenient : Bool} {S : Compiled.Schema} {s s' : LoadSt Unit}
    (h : loadUnits std units lenient s = .ok S s') : ∃ own, RulesOk S.types S.ruled own (uuidSteps std) := by
  obtain ⟨he, own, hr⟩ := loadUnits_ok h
  have hr : ∀ (d : Nat) r, S.ruled.rule d = some r → RuleOk S.types own (uuidSteps std) d r := fun d r h => hr d r (by
    rw [← Std.HashMap.get?_eq_getElem?]; exact h)
  refine ⟨own, fun d r h => (hr d r h).root, fun d r h => (hr d r h).cost, fun d r h => (hr d r h).args, fun d r h => (hr d r h).once, fun d r h => (hr d r h).own,
    fun n r h => hstd.time n r ?_, fun r h => hstd.uuid r ?_, hstd.uuidLe⟩
  · rw [← Std.HashMap.get?_eq_getElem?, ← he]; exact h
  · rw [← he]; exact h

/-- No rules at all are within every limit: the standard modules are loaded so. -/
theorem stdOk_none : StdOk {} := StdOk.of (fun n r h => by simp at h) (fun r h => by cases h)

theorem except_bind {ε α β : Type} {x : Except ε α} {f : α → Except ε β} {b : β} (h : (x >>= f) = .ok b) : ∃ a, x = .ok a ∧ f a = .ok b := by
  cases x with
  | error e => cases h
  | ok a => exact ⟨a, rfl, h⟩

theorem rulesByName_ok {id text n : String} {r : TRule} (h : (rulesByName id text)[n]? = some r) : ∃ T own uuid d, RuleOk T own uuid d r := by
  unfold rulesByName at h
  split at h
  · next S hl =>
    have hS : ∃ own uuid, ∀ (d : Nat) r, S.rules[d]? = some r → RuleOk S.types own uuid d r := by
      unfold loadTextWith at hl
      obtain ⟨file, _, hl⟩ := except_bind hl
      obtain ⟨imports, _, hl⟩ := except_bind hl
      unfold load at hl
      split at hl
      · next S' _ he => cases hl; obtain ⟨_, own, h⟩ := loadUnits_ok he; exact ⟨own, _, h⟩
      · cases hl
    obtain ⟨own, uuid, hS⟩ := hS
    rw [Std.HashMap.fold_eq_foldl_toList] at h
    have fold : ∀ (l : List (Nat × TRule)) (m : Std.HashMap String TRule), (∀ x ∈ l, S.rules[x.1]? = some x.2) →
        (∀ (n : String) (r : TRule), m[n]? = some r → ∃ d : Nat, S.rules[d]? = some r) →
        ∀ (n : String) (r : TRule), (l.foldl (fun m x => m.insert S.types.defs[x.1]!.name x.2) m)[n]? = some r → ∃ d : Nat, S.rules[d]? = some r := by
      intro l
      induction l with
      | nil => intro m _ hm; exact hm
      | cons x l ih =>
        intro m hl hm
        refine ih _ (fun y hy => hl y (List.mem_cons_of_mem _ hy)) fun n r h => ?_
        rw [Std.HashMap.getElem?_insert] at h
        split at h
        · cases h; exact ⟨x.1, hl x List.mem_cons_self⟩
        · exact hm n r h
    obtain ⟨d, hd⟩ := fold S.rules.toList {} (fun x hx => Std.HashMap.mem_toList_iff_getElem?_eq_some.mp hx) (fun n r h => by simp at h) n r h
    exact ⟨S.types, own, uuid, d, hS d r hd⟩
  · simp at h

/-- **The rules of `std/time` and `std/uuid` keep to their steps**, as they are read from their published schemas by the same `load`. -/
theorem stdOk : StdOk stdRulesOf := by
  have key : ∀ (t u : Std.HashMap String TRule), (∀ (n : String) (r : TRule), t[n]? = some r → ∃ T own uuid d, RuleOk T own uuid d r) →
      (∀ (n : String) (r : TRule), u[n]? = some r → ∃ T own uuid d, RuleOk T own uuid d r) → StdOk { time := t, uuid := u.get? "Uuid" } :=
    fun t u ht hu => StdOk.of ht fun r h => hu "Uuid" r (by rw [← Std.HashMap.get?_eq_getElem?]; exact h)
  exact key _ _ (fun _ _ => rulesByName_ok) fun _ _ => rulesByName_ok

/-- A type that a value can be decoded with is a place of the schema. -/
theorem Schema.typeOf_at {S : Compiled.Schema} {F : Array Follow} (h : S.types.sound F = true) {name : String} {p : Pos} {stream : Bool}
    (hp : S.typeOf name = some (p, stream)) : S.types.isAt p = true := by
  unfold Schema.typeOf at hp
  obtain ⟨i, h1, h2⟩ := Option.bind_eq_some_iff.mp hp
  dsimp only at h2
  split at h2
  · cases h2
  · next hc =>
    cases h2
    have hi : i < S.types.defs.size := (Array.findIdx?_eq_some_iff_getElem.mp h1).1
    exact Types.closed_at h hi (by simpa using hc)

/-- `decode_within` for any rules of the standard modules that keep to their steps, and any place of the schema. -/
theorem Schema.decode_safe {std : Thunk StdRules} (hstd : StdOk std.get) {units : Array SUnit} (hu : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {S : Compiled.Schema} {s s' : LoadSt Unit}
    (hs : s.cost ≤ loadBudget) (h : loadUnits std units lenient s = .ok S s') {p : Pos} (hp : S.types.isAt p = true) (v : Value) :
    (∀ e, (S.decode p v).1 = .error e → e.code ≠ .stepBudget) ∧
    (S.decode p v).2.steps ≤ 101 * (S.decode p v).2.values + 65 * (S.decode p v).2.chars ∧
    (S.decode p v).2.values ≤ (measure v).1 ∧ (S.decode p v).2.chars ≤ (measure v).2 := by
  obtain ⟨F, hF⟩ := loadUnits_sound hu hs h
  obtain ⟨own, hR⟩ := Schema.rulesOk hstd h
  have h1 := Compiled.decode_safe hF hR v p (fun _ => 0) hp (.zero fun _ => rfl) {} (Nat.le_refl _)
  have h2 := decode_meets (T := S.types) (R := S.ruled) v p {}
  unfold Schema.decode
  cases hd : Compiled.decode S.types S.ruled p v {} with
  | ok x m =>
    rw [hd] at h1 h2
    obtain ⟨_, h1⟩ := h1
    simp only [metAfter, Met.bound] at h1 h2
    exact ⟨fun e he => (by cases he), by dsimp only; omega, by dsimp only; omega, by dsimp only; omega⟩
  | error e m =>
    rw [hd] at h1 h2
    obtain ⟨h1, h3⟩ := h1
    simp only [metAfter, Met.bound] at h3 h2
    exact ⟨fun e' he => (by cases he; exact h1), h3, by dsimp only; omega, by dsimp only; omega⟩

/--
**Checking takes at most 101 steps for each value and 65 for each character**
(core §9 item 8, §15, "The cost of decoding"; rules.md §7.4, §7.5, §9.6).
For every schema that `loadUnits` accepts, its files any that the parser
gives (`parse_parsed`), started as `load` starts it or with any cost within the budget, each of
its types and each value `v`: decoding `v`, every rule of the schema, of its
packages and of the standard modules checked, never ends with `step-budget`,
and takes at most `101 · values + 65 · characters` steps, the values and
characters being those of `v` (`measure`), with no allowance. It is so
whether `v` is accepted or not.
-/
theorem Schema.decode_within {units : Array SUnit} (hu : ∀ u ∈ units, u.file.Parsed) {lenient : Bool} {S : Compiled.Schema} {s s' : LoadSt Unit} (hs : s.cost ≤ loadBudget)
    (h : loadUnits stdRules units lenient s = .ok S s') {name : String} {p : Pos} {stream : Bool} (hp : S.typeOf name = some (p, stream)) (v : Value) :
    (∀ e, (S.decode p v).1 = .error e → e.code ≠ .stepBudget) ∧ (S.decode p v).2.steps ≤ 101 * (measure v).1 + 65 * (measure v).2 := by
  obtain ⟨F, hF⟩ := loadUnits_sound hu hs h
  obtain ⟨h1, h2, h3, h4⟩ := Schema.decode_safe (std := stdRules) stdOk hu hs h (Schema.typeOf_at hF hp) v
  exact ⟨h1, by omega⟩

/-- `Schema.decode_within` for a schema given as one text (`loadText`). -/
theorem decode_text_within {text : Text} {S : Compiled.Schema} (h : loadText text = .ok S) {name : String} {p : Pos} {stream : Bool}
    (hp : S.typeOf name = some (p, stream)) (v : Value) :
    (∀ e, (S.decode p v).1 = .error e → e.code ≠ .stepBudget) ∧ (S.decode p v).2.steps ≤ 101 * (measure v).1 + 65 * (measure v).2 := by
  unfold loadText loadTextWith at h
  obtain ⟨file, hf, h⟩ := except_bind h
  obtain ⟨imports, _, h⟩ := except_bind h
  unfold load at h
  split at h
  · next S' _ he =>
    cases h
    exact Schema.decode_within (fun u hu => by
      have : u = { id := "./schema", file, imports } := by simpa using hu
      subst this; exact parse_parsed (readText_ok hf).2) (Nat.zero_le _) he hp v
  · cases h

end Haus.Compiled
