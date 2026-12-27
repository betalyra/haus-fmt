import Haus.Compiled.Proofs.RuleMeaning
import Haus.Compiled.Proofs.Matching

/-!
# What the rule of a value costs (rules.md §7.4, §7.5)

`Stepped.itemsChars_le`: what a clause reads of its arguments' characters is
at most the steps that loading has added up for each, a pattern taking twice
its width. `clause_cost`: so a clause, given a value's arguments, takes at
most its operations and those steps.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-! ## Steps for each character, as a sum -/

/-- `steps` for each character of the arguments below `n`, which have `L` characters. -/
def weigh (steps : Std.HashMap Nat Nat) (L : Nat → Nat) (n : Nat) : Nat := ((List.range n).map fun i => steps.getD i 0 * L i).sum

theorem weigh_add (steps : Std.HashMap Nat Nat) (L : Nat → Nat) (a k : Nat) : ∀ n,
    weigh (steps.insert a (steps.getD a 0 + k)) L n = weigh steps L n + if a < n then k * L a else 0 := by
  intro n
  induction n with
  | zero => simp [weigh]
  | succ n ih =>
    simp only [weigh, List.range_succ, List.map_append, List.map_cons, List.map_nil, List.sum_append, List.sum_cons, List.sum_nil, Nat.add_zero] at ih ⊢
    rw [ih, Std.HashMap.getD_insert]
    by_cases h : a = n
    · subst h
      simp only [Nat.lt_irrefl, ↓reduceIte, BEq.rfl, Nat.lt_succ_self, Nat.add_mul]; omega
    · rw [ite_eq_right (show ¬ (a == n) = true by simpa using h)]
      by_cases h' : a < n
      · rw [ite_eq_left h', ite_eq_left (by omega)]; omega
      · rw [ite_eq_right h', ite_eq_right (by omega)]; omega

theorem le_sum_of_mem {x : Nat} {l : List Nat} (h : x ∈ l) : x ≤ l.sum := by
  induction l with
  | nil => cases h
  | cons y l ih =>
    rw [List.sum_cons]
    rcases List.mem_cons.mp h with rfl | h
    · omega
    · have := ih h; omega

section
variable {D : FileSt}

/-- What an operation reads of its arguments' characters is counted for each argument it reads, as many times as `Op.perChar` says. -/
theorem addReads_weigh {P : Prog} {L : Nat → Nat} {n v : Nat} {sem : Nat → V} (steps : Std.HashMap Nat Nat)
    (h : ∀ o, P.vals[v]!.key = .op o → ∀ a ∈ o.operands, (∀ i, P.vals[a]!.origin = some i → i < n) ∧ (sem a).chars ≤ orgLen P L a) :
    weigh steps L n + (opAt P.vals v).perChar * (opAt P.vals v).chars sem ≤ weigh (addReads P steps v) L n := by
  by_cases hv : ∃ o, P.vals[v]!.key = .op o
  case neg =>
    unfold addReads opAt
    cases hk : P.vals[v]!.key with
    | op o => exact absurd ⟨o, hk⟩ hv
    | _ => exact Nat.le_refl _
  obtain ⟨o, ho⟩ := hv
  replace h := h o ho
  have e : opAt P.vals v = o := by rw [opAt, ho]
  rw [e]
  unfold addReads
  rw [ho]
  dsimp only
  -- Each argument read adds its characters.
  have add : ∀ (l : List Nat) (steps : Std.HashMap Nat Nat), (∀ i ∈ l, i < n) →
      weigh (l.foldl (fun s a => s.insert a (s.getD a 0 + o.perChar)) steps) L n = weigh steps L n + o.perChar * (l.map L).sum := by
    intro l
    induction l with
    | nil => intro steps _; simp
    | cons a l ih =>
      intro steps hl
      rw [List.foldl_cons, ih _ fun i hi => hl i (List.mem_cons_of_mem _ hi), weigh_add, ite_eq_left (hl a List.mem_cons_self), List.map_cons, List.sum_cons, Nat.mul_add]
      omega
  have key : ∀ {ops : List Nat}, (∀ a ∈ ops, a ∈ o.operands) → ops = o.operands → o.reads (fun a => P.vals[a]!.origin) = (ops.filterMap fun a => P.vals[a]!.origin).eraseDups →
      o.chars sem = ops.foldl (fun n a => max n (sem a).chars) 0 →
      weigh steps L n + o.perChar * o.chars sem ≤ weigh ((o.reads fun a => P.vals[a]!.origin).foldl (fun s a => s.insert a (s.getD a 0 + o.perChar)) steps) L n := by
    intro ops hsub _ hr hc
    rw [hr, hc, add _ _ fun i hi => ?_]
    · refine Nat.add_le_add_left (Nat.mul_le_mul_left _ ?_) _
      have mx : ∀ (l : List Nat) (m B : Nat), m ≤ B → (∀ a ∈ l, (sem a).chars ≤ B) → l.foldl (fun n a => max n (sem a).chars) m ≤ B := by
        intro l
        induction l with
        | nil => intro m B h _; exact h
        | cons a l ih => intro m B h h'; exact ih _ B (Nat.max_le.mpr ⟨h, h' a List.mem_cons_self⟩) fun b hb => h' b (List.mem_cons_of_mem _ hb)
      refine mx _ _ _ (Nat.zero_le _) fun a ha => ?_
      have h1 := (h a (hsub a ha)).2
      unfold orgLen at h1
      cases hor : P.vals[a]!.origin with
      | none => rw [hor] at h1; exact Nat.le_trans h1 (Nat.zero_le _)
      | some i =>
        rw [hor] at h1
        refine Nat.le_trans h1 (le_sum_of_mem ?_)
        exact List.mem_map.mpr ⟨i, List.mem_eraseDups.mpr (List.mem_filterMap.mpr ⟨a, ha, hor⟩), rfl⟩
    · obtain ⟨a, ha, hor⟩ := List.mem_filterMap.mp (List.mem_eraseDups.mp hi)
      exact (h a (hsub a ha)).1 i hor
  cases o with
  | cmp _ _ _ _ | range _ _ _ _ | set _ _ _ => exact key (fun _ h => h) rfl rfl rfl
  | len _ arg =>
    cases arg with
    | true => exact key (fun _ h => h) rfl rfl rfl
    | false => exact Nat.le_refl _
  | _ => simp only [Op.reads, Op.chars, List.foldl_nil]; exact Nat.le_refl _

/-- The characters read by the conditions of a clause, those of its matches apart. -/
def rootsChars (vals : Array VInfo) (sem : Array V) (rs : List Root) : Nat := (rs.map (condChars vals sem)).sum
/-- The steps of the matches of a clause, for as many as `ms` has matchers. -/
def matchesSteps (sem : Array V) : List CItem' → List Matcher → Nat
  | [], _ => 0
  | .expr _ _ _ :: its, ms => matchesSteps sem its ms
  | .is arg _ _ _ _ _ :: its, ms => matchSteps sem arg (ms.headD default) + matchesSteps sem its ms.tail

theorem itemsChars_split {vals : Array VInfo} {sem : Array V} : ∀ (its : List CItem') (ms : List Matcher),
    itemsChars vals sem its ms = rootsChars vals sem (its.flatMap itemRoots) + matchesSteps sem its ms := by
  intro its
  induction its with
  | nil => intro ms; rfl
  | cons it its ih =>
    intro ms
    cases it with
    | expr r floats msg => simp only [itemsChars, List.flatMap_cons, itemRoots, rootsChars, List.map_append, List.sum_append, matchesSteps, ih, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil]; omega
    | is arg B bound checks caps msg =>
      have : (checks.toList.map (checkChars vals sem)).sum = rootsChars vals sem (checks.toList.flatMap usedRoots) := by
        generalize checks.toList = l
        induction l with
        | nil => rfl
        | cons c l ih =>
          rw [List.map_cons, List.sum_cons, ih, List.flatMap_cons, rootsChars, rootsChars, List.map_append, List.sum_append]
          congr 1
          cases c with
          | range _ _ _ => rfl
          | conds u => simp only [checkChars, usedRoots, List.map_map]; rfl
      simp only [itemsChars, List.flatMap_cons, itemRoots, matchesSteps, ih]
      rw [this, rootsChars, rootsChars, rootsChars, List.map_append, List.sum_append]; omega

/-- **What the conditions read is what loading has added up** (rules.md §7.5). -/
theorem rootsChars_le {P : Prog} {L : Nat → Nat} {n : Nat} {sem : Array V} (hP : ProgOk D P)
    (h : ∀ v, v < P.vals.size → (∀ a, P.vals[v]!.origin = some a → a < n) ∧ (sem[v]!).chars ≤ orgLen P L v) :
    ∀ (rs : List Root) (steps : Std.HashMap Nat Nat), FoundLt P rs →
      weigh steps L n + rootsChars P.vals sem rs ≤ weigh ((foundIn rs).foldl (addReads P) steps) L n := by
  have one : ∀ (l : List Nat) (steps : Std.HashMap Nat Nat), (∀ v ∈ l, v < P.vals.size) →
      weigh steps L n + (l.map fun v => (opAt P.vals v).perChar * (opAt P.vals v).chars (sem[·]!)).sum ≤ weigh (l.foldl (addReads P) steps) L n := by
    intro l
    induction l with
    | nil => intro steps _; exact Nat.le_refl _
    | cons v l ih =>
      intro steps h1
      have h3 := ih (addReads P steps v) (fun w hw => h1 w (List.mem_cons_of_mem _ hw))
      have h4 := addReads_weigh (v := v) (sem := (sem[·]!)) (L := L) (n := n) steps (fun o ho a ha => h a ?_)
      · rw [List.map_cons, List.sum_cons, List.foldl_cons]; omega
      · exact Nat.lt_trans (hP.operand (h1 v List.mem_cons_self) ho a ha) (h1 v List.mem_cons_self)
  intro rs
  induction rs with
  | nil => intro steps _; exact Nat.le_refl _
  | cons r rs ih =>
    intro steps h1
    have m1 : ∀ v ∈ r.1.toList, v ∈ foundIn (r :: rs) := fun v hv => by simp only [foundIn, List.flatMap_cons, List.mem_append]; exact .inl hv
    have m2 : ∀ v ∈ foundIn rs, v ∈ foundIn (r :: rs) := fun v hv => by simp only [foundIn, List.flatMap_cons, List.mem_append]; exact .inr hv
    have h3 := one r.1.toList steps (fun v hv => h1 v (m1 v hv))
    have h4 := ih (r.1.toList.foldl (addReads P) steps) (fun v hv => h1 v (m2 v hv))
    have e : foundIn (r :: rs) = r.1.toList ++ foundIn rs := by simp [foundIn]
    rw [e, List.foldl_append]
    simp only [rootsChars, List.map_cons, List.sum_cons, condChars] at h3 h4 ⊢
    omega

/-! ## Matches -/

def isMatch : CItem' → Bool
  | .is _ _ _ _ _ _ => true
  | .expr _ _ _ => false

theorem matchesSteps_append {sem : Array V} : ∀ (its : List CItem') (ms : List Matcher) (it : CItem') (more : List Matcher),
    ms.length = (its.filter isMatch).length → matchesSteps sem (its ++ [it]) (ms ++ more) = matchesSteps sem its ms + matchesSteps sem [it] more := by
  intro its
  induction its with
  | nil => intro ms it more h; have : ms = [] := by simpa using h
           subst this; simp [matchesSteps]
  | cons x its ih =>
    intro ms it more h
    cases x with
    | expr _ _ _ => simp only [List.cons_append, matchesSteps]; exact ih ms it more (by simpa [isMatch] using h)
    | is _ _ _ _ _ _ =>
      cases ms with
      | nil => simp [List.filter_cons, isMatch] at h
      | cons m ms =>
        simp only [List.cons_append, matchesSteps, List.headD_cons, List.tail_cons]
        rw [ih ms it more (by simpa [List.filter_cons, isMatch] using h)]; omega

/-- **A match takes twice the width of its pattern for each character** (rules.md §7.5), of the argument that it is on. -/
theorem matchSteps_le {P : Prog} {L : Nat → Nat} {sem : Array V} {arg : Nat} {B : Built} {A : Auto} {w : Nat} (hB : patAuto B = .ok (A, w))
    (hv : VOk D sem[arg]!) (h : (sem[arg]!).chars ≤ orgLen P L arg) :
    matchSteps sem arg (Matcher.make A B.tags) ≤ 2 * w * orgLen P L arg := by
  unfold matchSteps
  cases hs : sem[arg]! with
  | text s len =>
    rw [hs] at hv h
    simp only [VOk] at hv
    subst hv
    refine Nat.le_trans (run_steps_le hB s.toList) ?_
    rw [String.length_toList]
    exact Nat.mul_le_mul_left _ h
  | _ => exact Nat.zero_le _

/-- Step 5 of a clause adds what its matches take, and at most 64 steps for each character of an argument are left. -/
theorem patClause_weigh {env : Env} {sc : SClause} {Ms : Array Matcher} {steps : Std.HashMap Nat Nat} {ws : Array Nat} {t t' : LoadSt FileSt}
    (h : patClause env sc t = .ok (Ms, steps, ws) t') :
    (∀ i, steps.getD i 0 ≤ maxSteps) ∧ ∀ {L : Nat → Nat} {n : Nat} {sem : Array V},
      (∀ it ∈ sc.out.toList, ∀ arg B b c cs m, it = .is arg B b c cs m → VOk D sem[arg]! ∧
        (∀ a, sc.st.P.vals[arg]!.origin = some a → a < n) ∧ (sem[arg]!).chars ≤ orgLen sc.st.P L arg) →
      weigh sc.st.steps L n + matchesSteps sem sc.out.toList Ms.toList ≤ weigh steps L n := by
  unfold patClause at h
  dsimp only at h
  obtain ⟨⟨a, b, c⟩, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
  obtain ⟨h5, _⟩ := pure_ok h4
  simp only [Prod.mk.injEq] at h5
  obtain ⟨rfl, rfl, rfl⟩ := h5
  constructor
  · -- Every number of steps has been compared with the limit.
    rw [Std.HashMap.forIn_eq_forIn_toList] at h3
    have key := forIn_mem (Inv := fun pre (_ : PUnit) (_ : LoadSt FileSt) => ∀ x ∈ pre, x.2 ≤ maxSteps) (fun pre x _ u s r s' hi hr => by
      have hy : x.2 ≤ maxSteps := by
        by_cases hc : x.2 > maxSteps
        · rw [ite_eq_left hc] at hr; obtain ⟨_, _, hr, _⟩ := bind_ok hr; cases hr
        · omega
      obtain ⟨rfl, _⟩ := pure_ok (tooLarge_ite hr)
      refine ⟨_, rfl, fun y hy' => ?_⟩
      rcases List.mem_append.mp hy' with hy' | hy'
      · exact hi y hy'
      · rw [List.mem_singleton.mp hy']; exact hy) (by simp) h3
    intro i
    rw [Std.HashMap.getD_eq_getD_getElem?]
    cases hi : c[i]? with
    | none => simp
    | some k => exact key (i, k) (Std.HashMap.mem_toList_iff_getElem?_eq_some.mpr hi)
  · intro L n sem hs
    rw [← Array.forIn_toList] at h1
    have k := forIn_mem (Inv := fun pre (st : Array Nat × Array Matcher × Std.HashMap Nat Nat) (_ : LoadSt FileSt) =>
      st.2.1.toList.length = (pre.filter isMatch).length ∧ weigh sc.st.steps L n + matchesSteps sem pre st.2.1.toList ≤ weigh st.2.2 L n)
      (fun pre it hit st s r s' ⟨i1, i2⟩ hr => by
        obtain ⟨_, s1, _, k2⟩ := bind_ok hr
        cases it with
        | expr r fl msg =>
          dsimp only at k2
          obtain ⟨rfl, _⟩ := pure_ok k2
          refine ⟨_, rfl, by simpa [isMatch] using i1, ?_⟩
          have := matchesSteps_append (sem := sem) pre st.2.1.toList (.expr r fl msg) [] i1
          rw [List.append_nil] at this
          rw [this]; simpa [matchesSteps] using i2
        | is arg B bd ch cs msg =>
          dsimp only at k2
          obtain ⟨⟨A, w⟩, s2, k3, k4⟩ := bind_ok k2
          have hB := autoOf_ok k3
          obtain ⟨g1, g2, g3⟩ := hs _ hit _ _ _ _ _ _ rfl
          have hm := matchSteps_le hB g1 g3
          dsimp only at k4
          have fin : ∀ {st' : Array Nat × Array Matcher × Std.HashMap Nat Nat}, st'.2.1 = st.2.1.push (Matcher.make A B.tags) →
              st'.2.2 = st.2.2.insert ((sc.st.P.vals[arg]!.origin).getD 0) (st.2.2.getD ((sc.st.P.vals[arg]!.origin).getD 0) 0 + 2 * w) →
              st'.2.1.toList.length = ((pre ++ [CItem'.is arg B bd ch cs msg]).filter isMatch).length ∧
              weigh sc.st.steps L n + matchesSteps sem (pre ++ [CItem'.is arg B bd ch cs msg]) st'.2.1.toList ≤ weigh st'.2.2 L n := by
            intro st' e1 e2
            refine ⟨by rw [e1]; simp [i1, List.filter_append, List.filter_cons, isMatch], ?_⟩
            rw [e1, e2, Array.toList_push, matchesSteps_append _ _ _ _ i1, weigh_add]
            simp only [matchesSteps, List.headD_cons, Nat.add_zero]
            have : matchSteps sem arg (Matcher.make A B.tags) ≤ if (sc.st.P.vals[arg]!.origin).getD 0 < n then 2 * w * L ((sc.st.P.vals[arg]!.origin).getD 0) else 0 := by
              refine Nat.le_trans hm ?_
              unfold orgLen
              cases ho : sc.st.P.vals[arg]!.origin with
              | none => simp
              | some i => simp [g2 i ho]
            omega
          cases hcl : sc.clause with
          | case _ _ _ =>
            rw [hcl] at k4
            obtain ⟨rfl, _⟩ := pure_ok k4; exact ⟨_, rfl, fin rfl rfl⟩
          | tag _ _ _ =>
            rw [hcl] at k4
            obtain ⟨rfl, _⟩ := pure_ok (badRule_ite k4); exact ⟨_, rfl, fin rfl rfl⟩) ⟨rfl, by simp [matchesSteps]⟩ h1
    exact k.2

/-! ## The names of a clause, given its arguments -/

/-- The values of a clause's names: the arguments' by `ρ`, a capture's what its match took, if there was one. -/
def capsEnv (ρ : String → V) : List MItem → List Matcher → String → V
  | [], _ => ρ
  | .expr _ _ _ :: its, ms => capsEnv ρ its ms
  | .is arg _ _ caps _ :: its, ms => fun n => match capOf caps n with
    | some (t, iv, _) => match ρ arg with
      | .text s _ => match ((ms.headD default).run s.toList).1 with
        | some at_ => capVal s.toList.toArray at_ t iv.isSome
        | none => .absent
      | _ => .absent
    | none => capsEnv ρ its ms.tail n

theorem capOf_none {caps : List MCap} {n : String} (h : n ∉ caps.map (·.2.2)) : capOf caps n = none := by
  unfold capOf
  rw [List.find?_eq_none]
  intro c hc he
  exact h (List.mem_map.mpr ⟨c, hc, by simpa using he⟩)

theorem capOf_mem {caps : List MCap} (hn : (caps.map (·.2.2)).Nodup) {c : MCap} (h : c ∈ caps) : capOf caps c.2.2 = some c := by
  obtain ⟨j, hj⟩ := List.mem_iff_getElem?.mp h
  exact capOf_get hn j c hj

theorem capsEnv_args {ρ : String → V} : ∀ {ms : List MItem} {Ms : List Matcher} {n : String}, n ∉ (ms.flatMap fun m => m.caps.map (·.2.2)) →
    capsEnv ρ ms Ms n = ρ n := by
  intro ms
  induction ms with
  | nil => intro Ms n _; rfl
  | cons m ms ih =>
    intro Ms n h
    rw [List.flatMap_cons, List.mem_append, not_or] at h
    cases m with
    | expr _ _ _ => exact ih h.2
    | is arg bd chs caps msg => simp only [capsEnv]; rw [capOf_none (caps := caps) h.1]; exact ih h.2

theorem capsEnv_ok {ρ : String → V} (h : ∀ n, VOk D (ρ n) ∧ (ρ n).plain = ρ n) : ∀ (ms : List MItem) (Ms : List Matcher) (n : String),
    VOk D (capsEnv ρ ms Ms n) ∧ (capsEnv ρ ms Ms n).plain = capsEnv ρ ms Ms n := by
  intro ms
  induction ms with
  | nil => intro Ms n; exact h n
  | cons m ms ih =>
    intro Ms n
    cases m with
    | expr _ _ _ => exact ih Ms n
    | is arg bd chs caps msg =>
      simp only [capsEnv]
      split
      · split
        · split
          · exact ⟨capVal_ok _ _ _ _, capVal_plain _ _ _ _⟩
          · exact ⟨trivial, rfl⟩
        · exact ⟨trivial, rfl⟩
      · exact ih _ n

/-- `capsEnv` gives each capture what its match took, and no more characters than the matched text has. -/
theorem capsEnv_match {ρ0 ρ : String → V} (h0 : ∀ n, VOk D (ρ0 n)) : ∀ {ms : List MItem} {Ms : List Matcher},
    (ms.flatMap fun m => m.caps.map (·.2.2)).Nodup → (∀ n ∈ (ms.flatMap fun m => m.caps.map (·.2.2)), ρ n = capsEnv ρ0 ms Ms n) →
    (∀ arg bd chs caps msg, MItem.is arg bd chs caps msg ∈ ms → ρ arg = ρ0 arg) → MatchEnv ρ ms Ms ∧ CapsText ρ ms := by
  intro ms
  induction ms with
  | nil => intro Ms _ _ _; exact ⟨trivial, fun _ _ _ _ _ h => by cases h⟩
  | cons m ms ih =>
    intro Ms hn he ha
    rw [List.flatMap_cons] at hn he
    obtain ⟨hn1, hn2, hn3⟩ := List.nodup_append.mp hn
    cases m with
    | expr _ _ _ =>
      obtain ⟨g1, g2⟩ := ih (Ms := Ms) hn2 (fun n hm => he n (List.mem_append_right _ hm)) fun arg bd chs caps msg hm => ha arg bd chs caps msg (List.mem_cons_of_mem _ hm)
      exact ⟨g1, fun arg bd chs caps msg hm => g2 arg bd chs caps msg (by simpa using hm)⟩
    | is arg bd chs caps msg =>
      have hrest : ∀ n ∈ (ms.flatMap fun m => m.caps.map (·.2.2)), ρ n = capsEnv ρ0 ms Ms.tail n := by
        intro n hm
        rw [he n (List.mem_append_right _ hm)]
        simp only [capsEnv]
        rw [capOf_none (caps := caps) fun h => hn3 n h n hm rfl]
      obtain ⟨g1, g2⟩ := ih (Ms := Ms.tail) hn2 hrest fun arg bd chs caps msg hm => ha arg bd chs caps msg (List.mem_cons_of_mem _ hm)
      have harg := ha arg bd chs caps msg List.mem_cons_self
      have hcap : ∀ c ∈ caps, ρ c.2.2 = match ρ0 arg with
          | .text s _ => match ((Ms.headD default).run s.toList).1 with
            | some at_ => capVal s.toList.toArray at_ c.1 c.2.1.isSome
            | none => .absent
          | _ => .absent := by
        intro c hc
        rw [he c.2.2 (List.mem_append_left _ (List.mem_map.mpr ⟨c, hc, rfl⟩))]
        simp only [capsEnv]
        rw [capOf_mem (caps := caps) hn1 hc]
      refine ⟨⟨fun s len at_ n h1 h2 c hc => ?_, g1⟩, fun arg' bd' chs' caps' msg' hm => ?_⟩
      · rw [hcap c hc, ← harg, h1]; dsimp only; rw [h2]
      · rcases List.mem_cons.mp hm with hm | hm
        · cases hm
          intro t iv n hc
          rw [hcap _ hc, harg]
          have h1 := h0 arg
          cases hv : ρ0 arg with
          | text s len =>
            rw [hv] at h1
            dsimp only
            split
            · have := capVal_chars s ‹_› t iv.isSome
              simp only [V.chars]
              rw [show len = s.length from h1]; exact this
            · exact Nat.zero_le _
          | _ => exact Nat.zero_le _
        · exact g2 _ _ _ _ _ hm

/-! ## A clause -/

theorem weigh_congr {steps : Std.HashMap Nat Nat} {L L' : Nat → Nat} {n : Nat} (h : ∀ i, i < n → L i = L' i) : weigh steps L n = weigh steps L' n := by
  unfold weigh
  congr 1
  exact List.map_congr_left fun i hi => by rw [h i (List.mem_range.mp hi)]

/--
What a clause gives for the values `a` of its names, in the order its binder
binds them, is what its conditions `ms` say as they are written, their calls
written out (`mItems`); the captures have what the matchers `Ms` of its
patterns took (`MatchEnv`).
-/
def Decides (callN : String → List Inl → Inl) (sc : SClause) (Ms : Array Matcher) (a : Nat → V) (r : Option String) : Prop :=
  ∃ (names : List String) (ms : List MItem) (ρ : String → V), ClauseWritten callN names sc.binds sc.clause ms ∧
    (∀ j, j < names.length → ρ names[j]! = a j) ∧ MatchEnv ρ ms Ms.toList ∧ r = mItems ρ ms Ms.toList

/--
**A clause takes at most its operations and, for each character of an
argument, the steps that loading has added up** (rules.md §7.4, §7.5), with
one operation left for each nested binder (`Clause.nested`), and decides what its conditions say as they are written (`Decides`). `a` are the
values of the names its binder binds (for a tag clause one, the
tag), which stand in the first places.
-/
theorem ClauseMeans.cost {callN : String → List Inl → Inl} {env : Env} {sc : SClause} (h : ClauseMeans D callN sc) {Ms : Array Matcher}
    {steps : Std.HashMap Nat Nat} {ws : Array Nat} {takes : (Nat → Option Nat) → Takes} {cl : RClause} {t t1 t2 t3 : LoadSt FileSt}
    (hp : patClause env sc t = .ok (Ms, steps, ws) t1) (hf : finish sc.st sc.out Ms sc.named takes t2 = .ok cl t3) :
    ∃ place : Nat → Nat, cl.takes = takes (fun v => if (placesRead cl.items cl.init.size)[place v]! then some (place v) else none) ∧ cl.ops = sc.st.ops ∧
      (cl.names = (sc.clause.args sc.binds).length ∧ ((sc.clause.args sc.binds).length = 0 → Quiet cl)) ∧
      (∀ j, j < (sc.clause.args sc.binds).length → j < cl.init.size ∧ cl.init[j]! = .absent ∧ place sc.named[j]! = j) ∧
      ∀ {sets : Array PSet}, (∀ (i : Nat) T, D.psets[i]? = some T → sets[i]? = some T) → ∀ (a : Nat → V) (vs : Array V),
        (∀ j, VOk D (a j) ∧ (a j).plain = a j) → (∀ (j : Nat) b, (sc.clause.args sc.binds)[j]? = some b → b.reads = false → (a j).chars = 0) →
        vs.size = cl.init.size → (∀ j, j < (sc.clause.args sc.binds).length → vs[j]! = a j) →
        (∀ i, (sc.clause.args sc.binds).length ≤ i → vs[i]! = cl.init[i]!) →
        ∃ r k, Gives (cl.run sets vs) r k ∧ sc.clause.nested + k ≤ cl.ops + weigh steps (fun j => (a j).chars) (sc.clause.args sc.binds).length ∧ Decides callN sc Ms a r := by
  obtain ⟨names, ms, κ, ι, h1, h2, h3, h4, h5, hT, hnd, hma, hrun⟩ := h
  obtain ⟨place, k1, k2, kq, k3, k4, k5⟩ := hrun hf
  refine ⟨place, k1, k2, by rw [h1]; exact kq, fun j hj => ?_, ?_⟩
  · rw [h1] at hj
    obtain ⟨g1, g2⟩ := k3 j hj
    rw [k4 j hj] at g1 g2
    exact ⟨g1, g2, k4 j hj⟩
  intro sets hsets a vs ha hr hvs hva hvi
  rw [h1] at hva hvi ⊢
  obtain ⟨hn1, hn2, hn3⟩ := List.nodup_append.mp hnd
  -- The names' values.
  let ρ0 : String → V := fun n => match names.idxOf? n with | some j => a j | none => .absent
  have hρ0 : ∀ j, j < names.length → ρ0 names[j]! = a j := by
    intro j hj
    have : names.idxOf? names[j]! = some j := by
      rw [List.idxOf?_eq_some_iff]
      refine ⟨hj, by simp [hj], fun i hi he => ?_⟩
      have := (List.nodup_iff_pairwise_ne.mp hn1)
      rw [List.pairwise_iff_getElem] at this
      exact this i j (by omega) hj hi (by simpa [hj] using he)
    simp only [ρ0, this]
  have hok0 : ∀ n, VOk D (ρ0 n) ∧ (ρ0 n).plain = ρ0 n := by
    intro n; simp only [ρ0]; split
    · exact ha _
    · exact ⟨trivial, rfl⟩
  have hargn : ∀ j, j < names.length → capsEnv ρ0 ms Ms.toList names[j]! = a j := by
    intro j hj
    rw [capsEnv_args fun hm => hn3 names[j]! (by simp [hj]) _ hm rfl]; exact hρ0 j hj
  obtain ⟨hM, hct⟩ := capsEnv_match (ρ := capsEnv ρ0 ms Ms.toList) (Ms := Ms.toList) (fun n => (hok0 n).1) hn2 (fun _ _ => rfl) fun arg bd chs caps msg hm => by
    obtain ⟨j, hj, rfl⟩ := hma _ _ _ _ _ hm
    rw [hargn j hj, hρ0 j hj]
  obtain ⟨lam, n, l1, l2, l3, l4⟩ := k5 hsets (capsEnv ρ0 ms Ms.toList) vs (capsEnv_ok hok0 ms Ms.toList) hM hvs
    (fun j hj => by rw [k4 j hj, hva j hj, hargn j hj]) (fun i hi => hvi i (by
      by_cases hlt : i < names.length
      · exact absurd (k4 i hlt).symm (hi i hlt)
      · omega))
  have hv := l4 (fun j b hj hb => by
    have := (List.getElem?_eq_some_iff.mp hj).1
    rw [hargn j (by omega)]; exact hr j b hj hb) hct
  refine ⟨_, n, l2, Nat.le_trans l3 ?_, names, ms, _, h2, hargn, hM, rfl⟩
  rw [k2]
  refine Nat.add_le_add_left ?_ _
  rw [weigh_congr (L' := fun j => (capsEnv ρ0 ms Ms.toList names[j]!).chars) fun j hj => by rw [hargn j hj]]
  -- What the conditions read, then what the matches take.
  have r1 := rootsChars_le hT.prog hv (sc.out.toList.flatMap itemRoots) {} hT.found
  rw [← hT.steps] at r1
  have r2 := (patClause_weigh (D := D) hp).2 (L := fun j => (capsEnv ρ0 ms Ms.toList names[j]!).chars) (n := names.length) (sem := sc.st.P.sem D.psets lam)
    (fun it hit arg B b c cs m he => by
      subst he
      obtain ⟨j, hj, he⟩ : ∃ j, j < (sc.clause.args sc.binds).length ∧ arg = sc.named[j]! := by
        have key : ∀ {its : List CItem'}, ItemsOrg sc.st.P sc.named (sc.clause.args sc.binds).length its → CItem'.is arg B b c cs m ∈ its →
            ∃ j, j < (sc.clause.args sc.binds).length ∧ arg = sc.named[j]! := by
          intro its
          induction its with
          | nil => intro _ h; cases h
          | cons it its ih =>
            intro ho hm
            rcases List.mem_cons.mp hm with rfl | hm'
            · obtain ⟨⟨j, g1, g2, _⟩, _⟩ := ho; exact ⟨j, g1, g2⟩
            · cases it with
              | expr _ _ _ => exact ih ho hm'
              | is _ _ _ _ _ _ => exact ih ho.2 hm'
        exact key hT.items hit
      obtain ⟨g1, g2, _⟩ := hT.args j _ (List.getElem?_eq_getElem hj)
      subst he
      have hval := sem_leaf hT.prog lam g1 g2 (.inl ⟨j, rfl⟩)
      rw [hval, l1 j (by omega)]
      obtain ⟨g3, g4⟩ := hv _ g1
      rw [hval, l1 j (by omega)] at g4
      exact ⟨(capsEnv_ok hok0 ms Ms.toList _).1, g3, g4⟩)
  rw [itemsChars_split]
  have e : weigh {} (fun a => (capsEnv ρ0 ms Ms.toList names[a]!).chars) names.length = 0 := by
    unfold weigh
    generalize List.range names.length = l
    induction l with
    | nil => rfl
    | cons x l ih => rw [List.map_cons, List.sum_cons, ih]; simp
  omega

/-! ## A rule -/

/-- The characters of a value that a rule can read. -/
def typedChars (x : Typed) : Nat := (ofTyped true x).chars
/-- Those of the part of the arguments `xs` at a path. -/
def charsAt (xs : List Typed) (path : List Nat) : Nat := typedChars (argAt xs.toArray path)

theorem ofTyped_quiet (x : Typed) : (ofTyped false x).chars = 0 := by cases x <;> rfl

theorem ofTyped_ok (r : Bool) (x : Typed) : VOk D (ofTyped r x) ∧ (ofTyped r x).plain = ofTyped r x ∧ (ofTyped r x).chars ≤ typedChars x := by
  refine ⟨?_, ?_, ?_⟩
  · unfold ofTyped; split <;> simp [VOk]
  · unfold ofTyped; split <;> rfl
  · cases r with
    | false => rw [ofTyped_quiet]; exact Nat.zero_le _
    | true => exact Nat.le_refl _

/-- How the clause `cl` was made of `sc`: step 5, then `finish`. -/
def Made (env : Env) (sc : SClause) (steps : Std.HashMap Nat Nat) (takes : (Nat → Option Nat) → Takes) (cl : RClause) : Prop :=
  ∃ (Ms : Array Matcher) (ws : Array Nat) (t t1 t2 t3 : LoadSt FileSt), patClause env sc t = .ok (Ms, steps, ws) t1 ∧
    finish sc.st sc.out Ms sc.named takes t2 = .ok cl t3

/-- What a case clause takes of the arguments. -/
def caseTakes (sc : SClause) (b : Binder) (place : Nat → Option Nat) : Takes :=
  (b.takes (fun i => (place sc.named[i]!).map fun dst => .name dst sc.binds[i]!.reads) 0).1

/-- The clauses of a rule, and its arguments with their steps, are those of the clauses it was made of. -/
structure MadeOf (env : Env) (l : List SClause) (R : TRule) : Prop where
  tag : ∀ cl, R.tag = some cl → ∃ sc ∈ l, (∃ p m o, sc.clause = .tag p m o) ∧ ∃ steps, Made env sc steps (fun _ => .nil) cl
  cases : ∀ tag cl, R.cases[tag]? = some cl → ∃ sc ∈ l, ∃ b cs o, sc.clause = .case b cs o ∧ b.tag = tag ∧ ∃ steps, Made env sc steps (caseTakes sc b) cl ∧
    (argSteps b.tag sc.binds steps).toList.Sublist R.args.toList
  args : ∀ a ∈ R.args, ∃ sc ∈ l, ∃ b cs o, sc.clause = .case b cs o ∧ a.tag = b.tag ∧ ∃ x ∈ sc.binds, a.path = x.path ∧ a.through = x.through

theorem Added.madeOf {env : Env} {l : List SClause} {st0 st : TRule × Array Nat} (h : Added D env st0 l st)
    (h0 : st0.1.tag = none ∧ st0.1.cases = {} ∧ st0.1.args = #[]) : MadeOf env l st.1 := by
  induction h with
  | nil =>
    obtain ⟨h1, h2, h3⟩ := h0
    exact ⟨fun cl h => (by rw [h1] at h; cases h), fun tag cl h => (by rw [h2] at h; simp at h), fun a h => (by rw [h3] at h; simp at h)⟩
  | @snoc l st1 st2 sc s s' _ hs k0 ih =>
    unfold addClause at k0
    obtain ⟨⟨Ms, steps, ws⟩, s1, k1, hr⟩ := bind_ok k0
    dsimp only at hr
    have old : ∀ {x : SClause}, x ∈ l → x ∈ l ++ [sc] := fun h => List.mem_append_left _ h
    cases hc : sc.clause with
    | tag p msg off =>
      rw [hc] at hr
      obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
      obtain ⟨rfl, _⟩ := pure_ok hr
      refine ⟨fun cl' h => ?_, fun tag cl' h => ?_, fun a h => ?_⟩
      · cases h; exact ⟨sc, by simp, ⟨p, msg, off, hc⟩, steps, Ms, ws, _, _, _, _, k1, k2⟩
      · obtain ⟨x, h1, h2⟩ := ih.cases tag cl' h; exact ⟨x, old h1, h2⟩
      · obtain ⟨x, h1, h2⟩ := ih.args a h; exact ⟨x, old h1, h2⟩
    | case b conds off =>
      rw [hc] at hr
      obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
      obtain ⟨rfl, _⟩ := pure_ok hr
      refine ⟨fun cl' h => ?_, fun tag cl' h => ?_, fun a h => ?_⟩
      · obtain ⟨x, h1, h2⟩ := ih.tag cl' h; exact ⟨x, old h1, h2⟩
      · dsimp only at h ⊢
        rw [Std.HashMap.getElem?_insert] at h
        split at h
        · next he =>
          cases h
          exact ⟨sc, by simp, b, conds, off, hc, by simpa using he, steps, ⟨Ms, ws, _, _, _, _, k1, k2⟩, by rw [Array.toList_append]; exact List.sublist_append_right _ _⟩
        · obtain ⟨x, h1, b', cs, o, h2, h3, st, h4, h5⟩ := ih.cases tag cl' h
          exact ⟨x, old h1, b', cs, o, h2, h3, st, h4, by rw [Array.toList_append]; exact h5.trans (List.sublist_append_left _ _)⟩
      · dsimp only at h
        rcases Array.mem_append.mp h with h | h
        · obtain ⟨x, h1, h2⟩ := ih.args a h; exact ⟨x, old h1, h2⟩
        · unfold argSteps at h
          obtain ⟨i, hi, rfl⟩ := Array.mem_mapIdx.mp h
          exact ⟨sc, by simp, b, conds, off, hc, rfl, _, Array.getElem_mem hi, rfl, rfl⟩

/-- The operations of the tag clause, of which there is one, and of the longest case clause. -/
theorem ops_le {l : List SClause} (h : (l.map (·.clause)).Pairwise Apart) :
    (∀ sc ∈ l, (∃ p m o, sc.clause = .tag p m o) → sc.st.ops = tagOps l) ∧ ∀ sc ∈ l, (∃ b cs o, sc.clause = .case b cs o) → sc.st.ops ≤ caseOps l := by
  constructor
  · have none : ∀ (l : List SClause) (n : Nat), (∀ sc ∈ l, ∃ b cs o, sc.clause = .case b cs o) →
        l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) n = n := by
      intro l
      induction l with
      | nil => intro n _; rfl
      | cons x l ih =>
        intro n h
        obtain ⟨b, cs, o, hx⟩ := h x List.mem_cons_self
        rw [List.foldl_cons, hx]; exact ih n fun y hy => h y (List.mem_cons_of_mem _ hy)
    have key : ∀ (l : List SClause) (n : Nat), (l.map (·.clause)).Pairwise Apart → ∀ sc ∈ l, (∃ p m o, sc.clause = .tag p m o) →
        l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then sc.st.ops else n) n = sc.st.ops := by
      intro l
      induction l with
      | nil => intro n _ sc h; cases h
      | cons x l ih =>
        intro n h sc hsc ⟨p, m, o, ht⟩
        rw [List.map_cons, List.pairwise_cons] at h
        rw [List.foldl_cons]
        rcases List.mem_cons.mp hsc with rfl | hsc
        · rw [none _ _ fun y hy => ?_]
          · rw [ht]; rfl
          · have := h.1 y.clause (List.mem_map.mpr ⟨y, hy, rfl⟩)
            rw [ht] at this
            cases hy' : y.clause with
            | case b cs o => exact ⟨b, cs, o, rfl⟩
            | tag _ _ _ => rw [hy'] at this; exact this.elim
        · exact ih _ h.2 sc hsc ⟨p, m, o, ht⟩
    exact fun sc hsc ht => (key l 0 h sc hsc ht).symm
  · have key : ∀ (l : List SClause) (n : Nat), n ≤ l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) n ∧
        ∀ sc ∈ l, (∃ b cs o, sc.clause = .case b cs o) → sc.st.ops ≤ l.foldl (fun n sc => if sc.clause matches .tag _ _ _ then n else max n sc.st.ops) n := by
      intro l
      induction l with
      | nil => intro n; exact ⟨Nat.le_refl _, fun _ h => by cases h⟩
      | cons x l ih =>
        intro n
        rw [List.foldl_cons]
        obtain ⟨h1, h2⟩ := ih (if x.clause matches .tag _ _ _ then n else max n x.st.ops)
        refine ⟨Nat.le_trans ?_ h1, fun sc hsc hc => ?_⟩
        · split
          · exact Nat.le_refl _
          · exact Nat.le_max_left _ _
        · rcases List.mem_cons.mp hsc with rfl | hsc
          · obtain ⟨b, cs, o, hb⟩ := hc
            refine Nat.le_trans ?_ h1
            rw [hb]; exact Nat.le_max_right _ _
          · exact h2 sc hsc hc
    exact (key l 0).2

/-- The steps for each character that a rule's clause for `tag` takes, over all it reads of the arguments `xs`. -/
def TRule.reads (r : TRule) (tag : String) (xs : List Typed) : Nat :=
  ((r.args.toList.filter (·.tag == tag)).map fun a => a.steps * charsAt xs a.path).sum

theorem sum_sublist {l l' : List Nat} (h : l.Sublist l') : l.sum ≤ l'.sum := by
  induction h with
  | slnil => exact Nat.le_refl _
  | cons a _ ih => rw [List.sum_cons]; omega
  | cons_cons a _ ih => rw [List.sum_cons, List.sum_cons]; omega

theorem weigh_args {tag : String} {steps : Std.HashMap Nat Nat} {xs : List Typed} {bs : Array Bound} {L : Nat → Nat}
    (h : ∀ (j : Nat) (hj : j < bs.size), L j ≤ charsAt xs bs[j].path) :
    weigh steps L bs.size ≤ ((argSteps tag bs steps).toList.map fun a => a.steps * charsAt xs a.path).sum := by
  have e : (argSteps tag bs steps).toList.map (fun a => a.steps * charsAt xs a.path) =
      (List.range bs.size).map fun i => steps.getD i 0 * charsAt xs (bs[i]!).path := by
    refine List.ext_getElem (by simp [argSteps]) fun j h1 h2 => ?_
    have hj : j < bs.size := by simpa using h2
    simp [argSteps, hj]
  rw [e, weigh]
  have key : ∀ (l : List Nat), (∀ i ∈ l, i < bs.size) → (l.map fun i => steps.getD i 0 * L i).sum ≤ (l.map fun i => steps.getD i 0 * charsAt xs (bs[i]!).path).sum := by
    intro l
    induction l with
    | nil => intro _; exact Nat.le_refl _
    | cons i l ih =>
      intro hl
      have hi := hl i List.mem_cons_self
      rw [List.map_cons, List.sum_cons, List.map_cons, List.sum_cons]
      refine Nat.add_le_add (Nat.mul_le_mul_left _ ?_) (ih fun j hj => hl j (List.mem_cons_of_mem _ hj))
      have := h i hi
      simpa [hi] using this
  exact key _ fun i hi => List.mem_range.mp hi

/--
**The rule of a value takes at most the operations and, for each character
of its tag and of its arguments, the steps that the compile report gives**
(rules.md §7.4, §7.5): whatever the tag and the arguments are, the check ends
without the meter's word if so many steps are left. The operations are those
of its longest clause, although a value without payload can have two: the
case clause then takes nothing (`Quiet`). `sets` of `R` are the file's, as
`loadRules` puts them in.
-/
theorem RuleParts.cost {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {r : Rule} {R : TRule} (h : RuleParts D env callN T k r R)
    (hsets : ∀ (i : Nat) S, D.psets[i]? = some S → R.sets[i]? = some S) (tag : String) (xs : List Typed) :
    ∃ res n, Gives (R.check tag xs) res n ∧ n ≤ R.ops + maxSteps * tag.length + R.reads tag xs := by
  obtain ⟨compiled, st, c1, c2, c3, c4, r0, r1, r2, r3⟩ := h.made
  have hmade := c4.madeOf ⟨rfl, rfl, rfl⟩
  obtain ⟨o1, o2⟩ := ops_le (l := compiled) (by rw [c1]; exact h.apart)
  -- The tag clause.
  have htag : ∃ res n, Gives (R.checkTag tag) res n ∧ n ≤ tagOps compiled + maxSteps * tag.length := by
    unfold TRule.checkTag
    cases ht : R.tag with
    | none => exact ⟨none, 0, .pure _, Nat.zero_le _⟩
    | some cl =>
      dsimp only
      rw [r1] at ht
      obtain ⟨sc, h1, ⟨p, m, o, h2⟩, steps, Ms, ws, t, t1, t2, t3, h3, h4⟩ := hmade.tag cl ht
      obtain ⟨_, g1, _⟩ := c2 sc h1
      obtain ⟨place, _, k2, _, k3, k4⟩ := g1.cost h3 h4
      have hargs : (sc.clause.args sc.binds) = [{ name := "", path := [], through := [], kind := .text, reads := true }] := by rw [h2]; rfl
      rw [hargs] at k3 k4
      simp only [List.length_singleton] at k3 k4
      obtain ⟨g2, g3, _⟩ := k3 0 (by omega)
      obtain ⟨res, n, g4, g5, _⟩ := k4 hsets (fun _ => .text tag tag.length) (cl.init.set! 0 (.text tag tag.length)) (fun _ => ⟨rfl, rfl⟩)
        (fun j b hj hb => by cases j with | zero => cases hj; cases hb | succ j => simp at hj) (by simp)
        (fun j hj => by have : j = 0 := by omega
                        subst this; simp [g2]) (fun i hi => by
          have : (0 : Nat) ≠ i := by omega
          simp [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, this])
      refine ⟨res, n, g4, Nat.le_trans (Nat.le_trans (Nat.le_add_left _ _) g5) ?_⟩
      have h64 := (patClause_weigh (D := D) h3).1 0
      rw [k2, o1 sc h1 ⟨p, m, o, h2⟩]
      refine Nat.add_le_add_left ?_ _
      simp only [weigh, List.range_one, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, V.chars, Nat.add_zero]
      exact Nat.mul_le_mul_right _ h64
  -- The clause of its case.
  have hcase : ∃ res n, Gives (match R.cases.get? tag with
      | none => (return none : DM (Option String))
      | some c => c.check R.sets xs) res n ∧
      n ≤ caseOps compiled + R.reads tag xs ∧ (xs = [] → n = 0) := by
    rw [Std.HashMap.get?_eq_getElem?]
    cases hc : R.cases[tag]? with
    | none => exact ⟨none, 0, .pure _, Nat.zero_le _, fun _ => rfl⟩
    | some cl =>
      dsimp only
      unfold RClause.check
      rw [r2] at hc
      obtain ⟨sc, h1, b, cs, o, h2, h6, steps, ⟨Ms, ws, t, t1, t2, t3, h3, h4⟩, h5⟩ := hmade.cases tag cl hc
      obtain ⟨g0, g1, _⟩ := c2 sc h1
      rw [h2] at g0
      obtain ⟨_, _, _, hpaths, _⟩ := g0
      obtain ⟨place, k1, k2, kq, k3, k4⟩ := g1.cost h3 h4
      by_cases hxs : xs = []
      · subst hxs
        rw [ite_eq_left (show ([] : List Typed).isEmpty = true from rfl)]
        by_cases hguard : (cl.names != 0) = true
        · rw [ite_eq_left hguard]; exact ⟨_, 0, .pure _, Nat.zero_le _, fun _ => rfl⟩
        rw [ite_eq_right hguard]
        obtain ⟨res, hq⟩ := (kq.2 (by rw [← kq.1]; simpa using hguard)).run R.sets cl.init
        exact ⟨res, 0, hq, Nat.zero_le _, fun _ => rfl⟩
      rw [ite_eq_right (by simpa using hxs)]
      have hargs : (sc.clause.args sc.binds) = sc.binds.toList := by rw [h2]; rfl
      rw [hargs] at k3 k4
      simp only [Array.length_toList] at k3 k4
      let read : Nat → Bool := fun i => (placesRead cl.items cl.init.size)[place sc.named[i]!]!
      let a : Nat → V := fun j => if read j then ofTyped sc.binds[j]!.reads (argAt xs.toArray sc.binds[j]!.path) else .absent
      obtain ⟨tk, htk⟩ : ∃ tk : Nat → Option Take, tk = fun i => ((if read i then some (place sc.named[i]!) else none).map fun dst => Take.name dst sc.binds[i]!.reads) := ⟨_, rfl⟩
      have hfill : fill cl.takes xs.toArray cl.init = putNames tk (argAt xs.toArray) b.paths 0 cl.init := by
        rw [k1, htk]
        refine (fill_takes (fun i t ht => ?_) b 0 xs.toArray cl.init).1
        dsimp only at ht
        split at ht
        · cases ht; exact ⟨_, _, rfl⟩
        · cases ht
      -- The nested binders are operations of the clause, counted when it was loaded.
      have hnests : cl.takes.nests = sc.clause.nested := by
        rw [k1, h2]
        refine takes_nests (fun i t ht => ?_) b 0
        dsimp only at ht
        split at ht
        · cases ht; exact ⟨_, _, rfl⟩
        · cases ht
      have hlen : b.paths.length = sc.binds.size := by rw [← hpaths]; simp
      have htks : ∀ i d r, i < sc.binds.size → tk i = some (.name d r) → read i = true ∧ d = i ∧ r = sc.binds[i]!.reads := by
        intro i d r hi ht
        rw [htk] at ht
        dsimp only at ht
        split at ht
        · next hr => cases ht; exact ⟨hr, (k3 i hi).2.2, rfl⟩
        · cases ht
      obtain ⟨p1, p2, p3⟩ := putNames_ok (take := tk) (get := argAt xs.toArray) b.paths 0 cl.init (fun i j d r r' _ hi _ hj h1 h2 => by
        have e1 := (htks i d r (by omega) h1).2.1
        have e2 := (htks j d r' (by omega) h2).2.1
        omega)
      rw [← hfill] at p1 p2 p3
      obtain ⟨res, n, g4, g5, _⟩ := k4 hsets a (fill cl.takes xs.toArray cl.init) (fun j => by
          simp only [a]; split
          · exact ⟨(ofTyped_ok _ _).1, (ofTyped_ok (D := D) _ _).2.1⟩
          · exact ⟨trivial, rfl⟩)
        (fun j b' hj hb => by
          simp only [a]; split
          · have : sc.binds[j]! = b' := by rw [Array.getElem?_toList] at hj; exact getElem!_of_getElem? hj
            rw [this, hb]; exact ofTyped_quiet _
          · rfl) p1
        (fun j hj => by
          obtain ⟨q1, q2, q3⟩ := k3 j hj
          have hpj : b.paths[j]? = some sc.binds[j]!.path := by rw [← hpaths]; simp [hj]
          simp only [a]
          split
          · next hr =>
            have := p2 j _ j sc.binds[j]!.reads hpj (by rw [Nat.zero_add, htk]; dsimp only; rw [ite_eq_left hr, q3]; rfl) q1
            exact this
          · next hr =>
            rw [p3 j fun j' r hj' ht => ?_, q2]
            rw [Nat.zero_add] at ht
            obtain ⟨e1, e2, _⟩ := htks j' j r (by omega) ht
            subst e2; exact hr e1)
        (fun i hi => p3 i fun j r hj ht => by
          rw [Nat.zero_add] at ht
          have := (htks j i r (by omega) ht).2.1; omega)
      refine ⟨res, cl.takes.nests + n, (Gives.spend _).bind g4, Nat.le_trans (hnests ▸ g5) ?_, fun h => absurd h hxs⟩
      rw [k2]
      refine Nat.add_le_add (o2 sc h1 ⟨b, cs, o, h2⟩) (Nat.le_trans (weigh_args (tag := b.tag) (xs := xs) fun j hj => ?_) ?_)
      · simp only [a]; split
        · rw [getElem!_pos sc.binds j hj]; exact (ofTyped_ok (D := D) _ _).2.2
        · exact Nat.zero_le _
      · unfold TRule.reads
        rw [r3]
        refine sum_sublist (List.Sublist.map _ ?_)
        have hf := h5.filter (fun a => a.tag == tag)
        rw [List.filter_eq_self.mpr fun a ha => ?_] at hf
        · exact hf
        · unfold argSteps at ha
          obtain ⟨i, hi, rfl⟩ := Array.mem_mapIdx.mp (Array.mem_toList_iff.mp ha)
          simpa using h6
  obtain ⟨r1', n1, t1', t2'⟩ := htag
  obtain ⟨r2', n2, t3', t4', t5'⟩ := hcase
  have m1 := Nat.le_max_left (tagOps compiled) (caseOps compiled)
  have m2 := Nat.le_max_right (tagOps compiled) (caseOps compiled)
  rw [← r0] at m1 m2
  unfold TRule.check
  cases ht : R.tag with
  | none =>
    refine ⟨r2', n2, t3', ?_⟩
    omega
  | some c =>
    dsimp only
    by_cases he : (!xs.isEmpty) = true
    · rw [ite_eq_left he]
      exact ⟨_, 0, .pure _, Nat.zero_le _⟩
    · rw [ite_eq_right he]
      cases r1' with
      | some m => exact ⟨some m, n1 + 0, t1'.bind (.pure _), by omega⟩
      | none =>
        have := t5' (by simpa using he)
        exact ⟨r2', n1 + n2, t1'.bind t3', by omega⟩

/-- The operations that a rule's compile report gives are at most 96, whichever of its clauses is the longest. -/
theorem RuleParts.ops_le {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {r : Rule} {R : TRule} (h : RuleParts D env callN T k r R) :
    R.ops ≤ maxCaseOps := by
  obtain ⟨_, _, _, _, c3, _, r0, _⟩ := h.made
  rw [r0]
  exact Nat.max_le.mpr ⟨Nat.le_trans c3.1 (by decide), c3.2⟩

/-! ## The arguments of a rule -/

mutual
/-- A binder binds a place of a value once. -/
theorem Binder.paths_nodup : ∀ b : Binder, b.paths.Nodup
  | .mk _ subs => by simpa only [Binder.paths] using (subsPaths_nodup subs 0).1
theorem subsPaths_nodup : ∀ (ss : List Sub) (i : Nat), (subsPaths ss i).Nodup ∧ ∀ p ∈ subsPaths ss i, ∃ j q, p = j :: q ∧ i ≤ j
  | [], i => ⟨by simp [subsPaths], by simp [subsPaths]⟩
  | .skip :: ss, i => by
    obtain ⟨h1, h2⟩ := subsPaths_nodup ss (i + 1)
    simp only [subsPaths]
    exact ⟨h1, fun p hp => by obtain ⟨j, q, a, b⟩ := h2 p hp; exact ⟨j, q, a, by omega⟩⟩
  | .name _ :: ss, i => by
    obtain ⟨h1, h2⟩ := subsPaths_nodup ss (i + 1)
    simp only [subsPaths, List.nodup_cons, List.mem_cons]
    refine ⟨⟨fun hp => ?_, h1⟩, fun p hp => ?_⟩
    · obtain ⟨j, q, a, b⟩ := h2 _ hp
      cases a; omega
    · rcases hp with rfl | hp
      · exact ⟨i, [], rfl, Nat.le_refl _⟩
      · obtain ⟨j, q, a, b⟩ := h2 p hp; exact ⟨j, q, a, by omega⟩
  | .bind b :: ss, i => by
    obtain ⟨h1, h2⟩ := subsPaths_nodup ss (i + 1)
    have h3 := Binder.paths_nodup b
    simp only [subsPaths]
    refine ⟨List.nodup_append.mpr ⟨?_, h1, fun p hp q hq he => ?_⟩, fun p hp => ?_⟩
    · exact List.pairwise_map.mpr (h3.imp fun h he => h (List.cons.inj he).2)
    · obtain ⟨r, _, rfl⟩ := List.mem_map.mp hp
      obtain ⟨j, s, a, b⟩ := h2 q hq
      subst he; cases a; omega
    · rcases List.mem_append.mp hp with hp | hp
      · obtain ⟨r, _, rfl⟩ := List.mem_map.mp hp; exact ⟨i, r, rfl, Nat.le_refl _⟩
      · obtain ⟨j, q, a, b⟩ := h2 p hp; exact ⟨j, q, a, by omega⟩
end

/-- No place of a case is read twice by a rule. -/
theorem Added.nodup {env : Env} {T : Types} {k : Nat} {l : List SClause} {st0 st : TRule × Array Nat} (h : Added D env st0 l st)
    (h0 : st0.1.tag = none ∧ st0.1.cases = {} ∧ st0.1.args = #[]) (ha : (l.map (·.clause)).Pairwise Apart) (hb : ∀ sc ∈ l, ClauseBinds T k sc.clause sc.binds) (tag : String) :
    ((st.1.args.toList.filter (·.tag == tag)).map (·.path)).Nodup := by
  induction h with
  | nil => rw [h0.2.2]; simp
  | @snoc l st1 st2 sc s s' h1 hs k0 ih =>
    rw [List.map_append] at ha
    obtain ⟨a1, _, a3⟩ := List.pairwise_append.mp ha
    have ih := ih a1 fun x hx => hb x (List.mem_append_left _ hx)
    have hm := h1.madeOf h0
    unfold addClause at k0
    obtain ⟨⟨Ms, steps, ws⟩, s1, k1, hr⟩ := bind_ok k0
    dsimp only at hr
    cases hc : sc.clause with
    | tag p msg off =>
      rw [hc] at hr
      obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
      obtain ⟨rfl, _⟩ := pure_ok hr
      exact ih
    | case b conds off =>
      rw [hc] at hr
      obtain ⟨cl, s2, k2, hr⟩ := bind_ok hr
      obtain ⟨rfl, _⟩ := pure_ok hr
      dsimp only
      rw [Array.toList_append, List.filter_append]
      have hbs := hb sc (by simp)
      rw [hc] at hbs
      obtain ⟨_, _, _, hpaths, _⟩ := hbs
      by_cases ht : b.tag = tag
      · have e1 : st1.1.args.toList.filter (·.tag == tag) = [] := by
          rw [List.filter_eq_nil_iff]
          intro a hx he
          obtain ⟨x, h2, b', cs, o, h3, h4, _⟩ := hm.args a (Array.mem_toList_iff.mp hx)
          have := a3 x.clause (List.mem_map.mpr ⟨x, h2, rfl⟩) sc.clause (by simp)
          rw [h3, hc] at this
          exact this (by rw [← h4, ht]; simpa using he)
        have e2 : (argSteps b.tag sc.binds steps).toList.filter (·.tag == tag) = (argSteps b.tag sc.binds steps).toList := by
          rw [List.filter_eq_self]
          intro a ha
          unfold argSteps at ha
          obtain ⟨i, hi, rfl⟩ := Array.mem_mapIdx.mp (Array.mem_toList_iff.mp ha)
          simpa using ht
        rw [e1, e2, List.nil_append]
        have e3 : (argSteps b.tag sc.binds steps).toList.map (·.path) = b.paths := by
          rw [← hpaths]
          exact List.ext_getElem (by simp [argSteps]) fun j h1 h2 => by simp [argSteps]
        rw [e3]; exact b.paths_nodup
      · have e2 : (argSteps b.tag sc.binds steps).toList.filter (·.tag == tag) = [] := by
          rw [List.filter_eq_nil_iff]
          intro a ha
          unfold argSteps at ha
          obtain ⟨i, hi, rfl⟩ := Array.mem_mapIdx.mp (Array.mem_toList_iff.mp ha)
          simpa using ht
        rw [e2, List.append_nil]; exact ih

/-- **What the arguments of a rule are** (rules.md §4.2): each is read through the types that its place leads to, and each place of a case once. -/
theorem RuleParts.args {env : Env} {callN : String → List Inl → Inl} {T : Types} {k : Nat} {r : Rule} {R : TRule} (h : RuleParts D env callN T k r R) :
    (∀ a ∈ R.args, ∃ cc i p x, T.case? k a.tag = some cc ∧ a.path = i :: p ∧ i < cc.args.size ∧ NameAt T cc.args[i]! p a.through x) ∧
    ∀ tag, ((R.args.toList.filter (·.tag == tag)).map (·.path)).Nodup := by
  obtain ⟨compiled, st, c1, c2, _, c4, _, _, _, r3⟩ := h.made
  rw [r3]
  refine ⟨fun a ha => ?_, c4.nodup (T := T) (k := k) ⟨rfl, rfl, rfl⟩ (by rw [c1]; exact h.apart) fun sc hsc => (c2 sc hsc).1⟩
  obtain ⟨sc, h1, b, cs, o, h2, h3, x, h4, h5, h6⟩ := (c4.madeOf ⟨rfl, rfl, rfl⟩).args a ha
  have hb := (c2 sc h1).1
  rw [h2] at hb
  obtain ⟨cc, h7, h8, _⟩ := hb
  obtain ⟨i, p, th, g1, g2, g3, g4⟩ := h8 x h4
  rw [List.nil_append] at g1 g2
  exact ⟨cc, i, p, _, by rw [h3]; exact h7, by rw [h5]; exact g1, g3, by rw [h6, g2]; exact g4⟩

end

end Haus.Compiled
