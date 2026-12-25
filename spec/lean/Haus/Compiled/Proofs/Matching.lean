import Haus.Compiled.Proofs.CoLive

/-!
# Matching: the answer and its steps (rules.md §7.5, §9.6)

`Matcher.run (Matcher.make A tags)` is what a check of `s is p` runs. For
every pattern that loads (`patAuto B = .ok (A, w)`, the one way loading gets
an automaton and its width):

* `run_eq_auto`: it answers what `Auto.run` answers, which the theorems of
  `Haus.RuleLang.Proofs` are about: the same texts, the same captures;
* `run_accepts`, `run_captures_eq`: hence the texts the pattern accepts, and
  the offsets of the one reading;
* `run_live_le`: it keeps at most `w` paths, one for each live position;
* `run_steps_le`: it takes at most `2 · w` steps for each character.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## The lookup -/

namespace Runs

theorem top_node (l : Runs) (lo hi q : Nat) (g : List Nat) (t : Nat) (r : Runs) : (node l lo hi q g t r).top = t := rfl

theorem build_spec (rs : Array (Nat × Nat × Nat × List Nat))
    (hs : ∀ i j, i ≤ j → j < rs.size → (rs[i]!).1 ≤ (rs[j]!).1) :
    ∀ (f lo hi : Nat), hi ≤ rs.size → hi - lo ≤ f →
      (build rs f lo hi).toList = (List.range' lo (hi - lo)).map (rs[·]!) ∧ (build rs f lo hi).Ok ∧
      ∀ x ∈ (build rs f lo hi).toList, x.2.1 ≤ (build rs f lo hi).top
  | 0, lo, hi, _, hf => by
    have : hi - lo = 0 := by omega
    simp [build, toList, Ok, this]
  | f + 1, lo, hi, hhi, hf => by
    unfold build
    by_cases hlh : hi ≤ lo
    · have : hi - lo = 0 := by omega
      simp [hlh, toList, Ok, this]
    · simp only [hlh, ite_false]
      have hm1 : lo ≤ (lo + hi) / 2 := by omega
      have hm2 : (lo + hi) / 2 < hi := by omega
      generalize (lo + hi) / 2 = mid at hm1 hm2
      obtain ⟨l1, l2, l3⟩ := build_spec rs hs f lo mid (by omega) (by omega)
      obtain ⟨r1, r2, r3⟩ := build_spec rs hs f (mid + 1) hi hhi (by omega)
      have hrange : List.range' lo (hi - lo) = List.range' lo (mid - lo) ++ mid :: List.range' (mid + 1) (hi - (mid + 1)) := by
        have h1 : mid :: List.range' (mid + 1) (hi - (mid + 1)) = List.range' (lo + (mid - lo)) (hi - mid) := by
          rw [show lo + (mid - lo) = mid by omega, show hi - mid = (hi - (mid + 1)) + 1 by omega, List.range'_succ]
        rw [h1, List.range'_append_1]
        congr 1; omega
      have hlst : ∀ x ∈ (build rs f lo mid).toList, x.1 ≤ (rs[mid]!).1 := by
        intro x hx
        rw [l1] at hx
        obtain ⟨i, hi', rfl⟩ := List.mem_map.mp hx
        rw [List.mem_range'_1] at hi'
        exact hs i mid (by omega) (by omega)
      have hrst : ∀ x ∈ (build rs f (mid + 1) hi).toList, (rs[mid]!).1 ≤ x.1 := by
        intro x hx
        rw [r1] at hx
        obtain ⟨i, hi', rfl⟩ := List.mem_map.mp hx
        rw [List.mem_range'_1] at hi'
        exact hs mid i (by omega) (by omega)
      simp only [toList, Ok, top_node]
      refine ⟨?_, ⟨l2, r2, by omega, fun x hx => ⟨hlst x hx, ?_⟩, fun x hx => ⟨hrst x hx, ?_⟩⟩, fun x hx => ?_⟩
      · rw [hrange, List.map_append, List.map_cons, l1, r1]
      · have := l3 x hx; omega
      · have := r3 x hx; omega
      · rcases List.mem_append.mp hx with hx | hx
        · have := l3 x hx; omega
        · rcases List.mem_cons.mp hx with rfl | hx
          · simp only; omega
          · have := r3 x hx; omega

end Runs

/-- The runs of the targets of a state, before they are sorted. -/
def rawRuns (A : Auto) (out : List (Nat × List Nat)) : List (Nat × Nat × Nat × List Nat) :=
  out.flatMap fun (q, g) => (A.sets.getD q []).map fun (lo, hi) => (lo, hi, q, g)

/-- **The lookup of a character** finds what trying every run of every target would, in another order. -/
theorem runsOf_find (A : Auto) (out : List (Nat × List Nat)) (c : Nat) :
    ((runsOf A out).find c []).Perm (((rawRuns A out).filter (Runs.holds c)).map fun x => (x.2.2.1, x.2.2.2)) := by
  let le (a b : Nat × Nat × Nat × List Nat) : Bool := a.1 ≤ b.1
  let rs := ((rawRuns A out).mergeSort le).toArray
  have hrun : runsOf A out = Runs.build rs rs.size 0 rs.size := rfl
  have hp : ((rawRuns A out).mergeSort le).Pairwise fun a b => le a b = true :=
    List.pairwise_mergeSort (fun a b c h1 h2 => by simp only [le, decide_eq_true_eq] at *; omega)
      (fun a b => by simp only [le, Bool.or_eq_true, decide_eq_true_eq]; omega) _
  have hs : ∀ i j, i ≤ j → j < rs.size → (rs[i]!).1 ≤ (rs[j]!).1 := by
    intro i j hij hj
    rcases Nat.lt_or_eq_of_le hij with hlt | rfl
    · have hj' : j < ((rawRuns A out).mergeSort le).length := by simpa [rs] using hj
      have := List.pairwise_iff_getElem.mp hp i j (by omega) hj' hlt
      simp only [le, decide_eq_true_eq] at this
      rw [getElem!_pos rs i (by omega), getElem!_pos rs j hj]
      simpa [rs] using this
    · exact Nat.le_refl _
  obtain ⟨h1, h2, _⟩ := Runs.build_spec rs hs rs.size 0 rs.size (Nat.le_refl _) (by omega)
  have h3 : (List.range' 0 (rs.size - 0)).map (rs[·]!) = rs.toList := by
    apply List.ext_getElem (by simp)
    intro i hi hi'
    simp only [List.length_map, List.length_range'] at hi
    simp only [List.getElem_map, List.getElem_range', Array.getElem_toList]
    rw [getElem!_pos rs _ (by omega)]
    congr 1; omega
  rw [hrun, Runs.find_eq c _ h2, h1, h3, List.append_nil]
  exact ((List.mergeSort_perm (rawRuns A out) le).filter _).map _

/-- The targets that read `c`, each with its tags. -/
theorem mem_runsOf_find {A : Auto} {out : List (Nat × List Nat)} {c : Char} {q : Nat} {g : List Nat} :
    (q, g) ∈ (runsOf A out).find c.toNat [] ↔ (q, g) ∈ out ∧ (A.sets.getD q []).mem c = true := by
  rw [(runsOf_find A out c.toNat).mem_iff]
  simp only [List.mem_map, List.mem_filter, rawRuns, List.mem_flatMap, CharSet.mem, List.any_eq_true, Runs.holds,
    Bool.and_eq_true, decide_eq_true_eq, Prod.exists, Prod.mk.injEq]
  constructor
  · rintro ⟨lo, hi, q', g', ⟨⟨a, b, hab, lo', hi', hl, rfl, rfl, rfl, rfl⟩, h⟩, rfl, rfl⟩
    exact ⟨hab, lo', hi', hl, h⟩
  · rintro ⟨hm, lo, hi, hl, h⟩
    exact ⟨lo, hi, q, g, ⟨⟨q, g, hm, lo, hi, hl, rfl, rfl, rfl, rfl⟩, h⟩, rfl, rfl⟩

/-- A character is in at most one run of a set whose runs are apart. -/
theorem one_run {s : CharSet} (hs : s.Pairwise fun r r' => r.2 < r'.1) (c : Nat) :
    (s.filter fun r => decide (r.1 ≤ c) && decide (c ≤ r.2)).length ≤ 1 := by
  induction hs with
  | nil => simp
  | @cons r s h _ ih =>
    rw [List.filter_cons]
    split
    · next hr =>
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hr
      have : s.filter (fun r => decide (r.1 ≤ c) && decide (c ≤ r.2)) = [] := by
        refine List.filter_eq_nil_iff.mpr fun r' hr' => ?_
        have := h r' hr'
        simp only [Bool.and_eq_true, decide_eq_true_eq]; omega
      simp [this]
    · exact ih

/-- Each target is found once, when a state has each target once and the sets' runs are apart. -/
theorem nodup_runsOf_find {A : Auto} {out : List (Nat × List Nat)} (ho : (out.map (·.1)).Nodup)
    (hs : ∀ q, (A.sets.getD q []).Pairwise fun r r' => r.2 < r'.1) (c : Nat) :
    (((runsOf A out).find c []).map (·.1)).Nodup := by
  rw [((runsOf_find A out c).map _).nodup_iff]
  induction out with
  | nil => simp [rawRuns]
  | cons x out ih =>
    obtain ⟨q, g⟩ := x
    simp only [List.map_cons, List.nodup_cons] at ho
    simp only [rawRuns, List.flatMap_cons, List.filter_append, List.map_append] at ih ⊢
    refine List.nodup_append.mpr ⟨?_, ih ho.2, ?_⟩
    · have h1 := one_run (hs q) c
      have h2 : ((((A.sets.getD q []).map fun (lo, hi) => (lo, hi, q, g)).filter (Runs.holds c)).map
          fun x => (x.2.2.1, x.2.2.2)).map (·.1) =
          ((A.sets.getD q []).filter fun r => decide (r.1 ≤ c) && decide (c ≤ r.2)).map fun _ => q := by
        rw [List.filter_map]
        simp only [List.map_map]
        rfl
      rw [h2]
      generalize (A.sets.getD q []).filter (fun r => decide (r.1 ≤ c) && decide (c ≤ r.2)) = l at h1
      match l, h1 with
      | [], _ => simp
      | [_], _ => simp
      | _ :: _ :: _, h1 => simp at h1
    · intro a ha b hb hab
      subst hab
      simp only [List.mem_map, List.mem_filter, List.mem_flatMap] at ha hb
      obtain ⟨_, ⟨_, ⟨⟨_, _, rfl⟩, _⟩, rfl⟩, rfl⟩ := ha
      obtain ⟨_, ⟨_, ⟨⟨⟨q', g'⟩, hm, ⟨_, _, rfl⟩⟩, _⟩, rfl⟩, hq⟩ := hb
      exact ho.1 (List.mem_map.mpr ⟨_, hm, hq⟩)

/-! ## The matcher's table is the automaton's -/

/-- What a table of shared runs holds. -/
def SharedOk (A : Auto) (shared : Std.HashMap (List (Nat × List Nat)) (Thunk Runs)) : Prop :=
  ∀ out r, shared.get? out = some r → r.get = runsOf A out

theorem share_step (A : Auto) {shared : Std.HashMap (List (Nat × List Nat)) (Thunk Runs)} (next : Array (Thunk Runs))
    (h : SharedOk A shared) (s : Nat) : ∃ shared' r, Matcher.share A (shared, next) s = (shared', next.push r) ∧
      r.get = runsOf A (A.out (Auto.unNum s)) ∧ SharedOk A shared' := by
  unfold Matcher.share
  dsimp only
  split
  · next r hr => exact ⟨_, r, rfl, h _ _ hr, h⟩
  · refine ⟨_, _, rfl, rfl, fun out r hr => ?_⟩
    rw [Std.HashMap.get?_eq_getElem?, Std.HashMap.getElem?_insert] at hr
    split at hr
    · next he =>
      simp only [beq_iff_eq] at he
      simp only [Option.some.injEq] at hr
      rw [← hr, ← he]; rfl
    · exact h out r hr

theorem share_fold (A : Auto) : ∀ (l : List Nat) (shared : Std.HashMap (List (Nat × List Nat)) (Thunk Runs))
    (next : Array (Thunk Runs)), SharedOk A shared →
      (l.foldl (Matcher.share A) (shared, next)).2.toList.map (·.get) =
        next.toList.map (·.get) ++ l.map fun s => runsOf A (A.out (Auto.unNum s))
  | [], _, _, _ => by simp
  | s :: l, shared, next, h => by
    obtain ⟨shared', r, he, hr, h'⟩ := share_step A next h s
    rw [List.foldl_cons, he, share_fold A l shared' _ h']
    simp [hr]

theorem make_next (A : Auto) (tags : Nat) (s : Option Nat) (hs : Auto.stateNum s ≤ A.size) :
    ((Matcher.make A tags).next.getD (Auto.stateNum s) (Thunk.pure .leaf)).get = runsOf A (A.out s) := by
  have h := share_fold A (List.range (A.size + 1)) {} (Array.mkEmpty (A.size + 1)) (fun out r h => by simp at h)
  have hn : Auto.stateNum s < A.size + 1 := by omega
  have h' : ((((List.range (A.size + 1)).foldl (Matcher.share A) ({}, Array.mkEmpty (A.size + 1))).2.toList.map
      (·.get))[Auto.stateNum s]?) = some (runsOf A (A.out s)) := by
    rw [h]; simp [hn, Auto.unNum_stateNum]
  rw [List.getElem?_map, Array.getElem?_toList] at h'
  obtain ⟨r, hr, hr'⟩ := Option.map_eq_some_iff.mp h'
  simp only [Matcher.make, Array.getD_eq_getD_getElem?, hr, Option.getD_some, hr']

theorem make_final (A : Auto) (tags : Nat) (s : Option Nat) (hs : Auto.stateNum s ≤ A.size) :
    (Matcher.make A tags).final.getD (Auto.stateNum s) none = (A.finals s).head? := by
  simp [Matcher.make, Array.getD_eq_getD_getElem?, show Auto.stateNum s < A.size + 1 by omega, Auto.unNum_stateNum]

/-- One character: every target of every live state that reads it, with its path. -/
theorem step_eq (m : Matcher) (c i : Nat) (live : List (Nat × Matcher.Trail)) :
    m.step c i live = (live.flatMap fun (s, trail) => ((m.next.getD s (Thunk.pure .leaf)).get.find c []).map
      fun (q, g) => (q + 1, Matcher.cross trail g i)).reverse := by
  have inner : ∀ (l : List (Nat × List Nat)) (trail : Matcher.Trail) (acc : List (Nat × Matcher.Trail)),
      l.foldl (fun acc (q, g) => (q + 1, Matcher.cross trail g i) :: acc) acc =
        (l.map fun (q, g) => (q + 1, Matcher.cross trail g i)).reverse ++ acc := by
    intro l trail
    induction l with
    | nil => intro acc; rfl
    | cons x l ih => intro acc; simp [ih]
  have outer : ∀ (acc : List (Nat × Matcher.Trail)), live.foldl (fun acc (s, trail) =>
      ((m.next.getD s (Thunk.pure .leaf)).get.find c []).foldl (fun acc (q, g) => (q + 1, Matcher.cross trail g i) :: acc) acc) acc =
      (live.flatMap fun (s, trail) => ((m.next.getD s (Thunk.pure .leaf)).get.find c []).map
        fun (q, g) => (q + 1, Matcher.cross trail g i)).reverse ++ acc := by
    induction live with
    | nil => intro acc; rfl
    | cons x live ih =>
      intro acc
      rw [List.foldl_cons, ih]
      simp only [inner, List.flatMap_cons, List.reverse_append, List.append_assoc]
  simpa [Matcher.step] using outer []

/-! ## One edge for each target -/

theorem nodup_dd {α : Type} [BEq α] [LawfulBEq α] : ∀ (l acc : List α), acc.Nodup → (dd acc l).Nodup
  | [], _, h => h
  | a :: l, acc, h => by
    simp only [dd]
    split
    · exact nodup_dd l acc h
    · next hc => exact nodup_dd l _ (List.nodup_cons.mpr ⟨by simpa using hc, h⟩)

/-- With one empty reading for each node and every position once, `first` names each position once. -/
theorem nodup_first : ∀ (e : Core), e.positions.Nodup → (∃ x, e.emp = some x) → ((glushkov e).first.map (·.1)).Nodup
  | .eps, _, _ => by simp [glushkov]
  | .sym _ _, _, _ => by simp [glushkov]
  | .seq a b, hp, ⟨x, hx⟩ => by
    simp only [Core.positions, List.nodup_append] at hp
    cases ha : a.emp with
    | none => simp [Core.emp, ha] at hx
    | some xa =>
      cases hb : b.emp with
      | none => cases xa <;> simp [Core.emp, ha, hb] at hx
      | some xb =>
        have iha := nodup_first a hp.1 ⟨_, ha⟩
        have ihb := nodup_first b hp.2.1 ⟨_, hb⟩
        have hsub := (glushkov_positions a).1
        have hsub' := (glushkov_positions b).1
        simp only [glushkov, List.map_append, emp_glushkov_empty a ha]
        refine List.nodup_append.mpr ⟨iha, ?_, ?_⟩
        · cases xa with
          | none => simp
          | some t => simpa [List.map_map, Function.comp_def] using ihb
        · intro p hp1 q hq hpq
          subst hpq
          obtain ⟨⟨p', t⟩, h1, rfl⟩ := List.mem_map.mp hp1
          simp only [List.mem_map, List.mem_flatMap] at hq
          obtain ⟨_, ⟨_, _, ⟨q', t'⟩, h2, rfl⟩, h3⟩ := hq
          simp only at h3
          subst h3
          exact hp.2.2 _ (hsub _ _ h1) _ (hsub' _ _ h2) rfl
  | .alt a b, hp, ⟨x, hx⟩ => by
    simp only [Core.positions, List.nodup_append] at hp
    have h1 : ∃ y, a.emp = some y := by
      cases ha : a.emp with
      | none => simp [Core.emp, ha] at hx
      | some y => exact ⟨y, rfl⟩
    have h2 : ∃ y, b.emp = some y := by
      obtain ⟨y, ha⟩ := h1
      cases hb : b.emp with
      | none => cases y <;> simp [Core.emp, ha, hb] at hx
      | some y => exact ⟨y, rfl⟩
    simp only [glushkov, List.map_append]
    refine List.nodup_append.mpr ⟨nodup_first a hp.1 h1, nodup_first b hp.2.1 h2, ?_⟩
    intro p hp1 q hq hpq
    subst hpq
    obtain ⟨⟨p', t⟩, h1, rfl⟩ := List.mem_map.mp hp1
    obtain ⟨⟨q', t'⟩, h2, h3⟩ := List.mem_map.mp hq
    simp only at h3
    subst h3
    exact hp.2.2 _ ((glushkov_positions a).1 _ _ h1) _ ((glushkov_positions b).1 _ _ h2) rfl
  | .opt a, hp, ⟨x, hx⟩ => by
    have h1 : ∃ y, a.emp = some y := by
      cases ha : a.emp with
      | none => simp [Core.emp, ha] at hx
      | some y => exact ⟨y, rfl⟩
    exact nodup_first a hp h1
  | .star a, hp, ⟨x, hx⟩ => by
    have h1 : ∃ y, a.emp = some y := by
      cases ha : a.emp with
      | none => simp [Core.emp, ha] at hx
      | some y => exact ⟨y, rfl⟩
    exact nodup_first a hp h1
  | .tag k a, hp, ⟨x, hx⟩ => by
    have h1 : ∃ y, a.emp = some y := by
      cases ha : a.emp with
      | none => simp [Core.emp, ha] at hx
      | some y => exact ⟨y, rfl⟩
    have := nodup_first a hp h1
    simpa [glushkov, List.map_map, Function.comp_def] using this

/-- No edge is stored twice. -/
theorem Loads.nodup_out {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) (s : Option Nat) : (A.out s).Nodup := by
  have hv : A.OutInRange := by rw [L.auto]; exact auto_outInRange B.core
  cases s with
  | none =>
    obtain ⟨x, hx⟩ := L.emp
    have hp : B.core.numbered.positions.Nodup := by rw [Core.numbered, number_positions]; exact List.nodup_range'
    have h := nodup_first B.core.numbered hp ⟨x, by rw [Core.numbered, number_emp]; exact hx⟩
    have he : A.out none = (glushkov B.core.numbered).first := by
      rw [L.auto]
      show ((B.core.number 0).1.flw).1.first = _
      rw [flw_fst, fl_first]; rfl
    rw [he]
    exact List.Pairwise.imp (fun {a b} h e => h (by rw [e])) (List.pairwise_map.mp h)
  | some p =>
    by_cases hp : p < A.size
    · have he : A.out (some p) = (groupFollow (B.core.number 0).2 ((B.core.number 0).1.flw.2 [] [])).getD p [] := by
        rw [L.auto]; rfl
      have hsz : A.size = (B.core.number 0).2 := by rw [L.auto]; rfl
      rw [he, groupFollow_getD _ _ ?_ p (hsz ▸ hp), (List.reverse_perm _).nodup_iff]
      · exact nodup_dd _ _ List.nodup_nil
      · intro p' q hm
        rw [mem_flw_nil] at hm
        have hq := ((glushkov_positions (B.core.number 0).1).2.2 _ _ _ hm).2
        rw [number_positions, List.mem_range'] at hq
        rw [number_snd]; omega
    · have hsz : A.follow.size = A.size := by rw [L.auto]; exact groupFollow_size _ _
      simp only [Auto.out, Array.getD_eq_getD_getElem?, Array.getElem?_eq_none (show A.follow.size ≤ p by omega), Option.getD_none]
      exact List.nodup_nil

/-- A live state has one edge to each target. -/
theorem Loads.nodup_targets {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) {s : Option Nat} {t : List Char}
    (hl : Live A t s) : ((A.out s).map (·.1)).Nodup := by
  have hs := L.noStop s s (mreach_of_live L.meets _ t rfl hl hl)
  have ht : A.twoTags s = false := by
    simp only [Auto.stopsAt, Bool.or_eq_false_iff, beq_self_eq_true, Bool.true_and] at hs
    exact hs.2
  refine List.pairwise_map.mpr (List.Pairwise.imp_of_mem (R := (· ≠ ·)) (fun {a b} ha hb hab he => ?_) (L.nodup_out s))
  have : A.twoTags s = true := (Auto.twoTags_iff A s).mpr ⟨a.1, a.2, b.2, ha, by rw [he]; exact hb, fun h => hab (Prod.ext he h)⟩
  rw [ht] at this; cases this

/-! ## The paths kept -/

/-- The tags crossed in an event list, with their offsets from `i` on, the first one first. -/
def crossed : Nat → List Ev → List (Nat × Nat)
  | _, [] => []
  | i, .chr _ _ :: u => crossed (i + 1) u
  | i, .tg t :: u => (t, i) :: crossed i u

theorem crossed_append : ∀ (u v : List Ev) (i : Nat), crossed i (u ++ v) = crossed i u ++ crossed (i + (Ev.text u).length) v
  | [], _, _ => by simp [crossed]
  | .chr _ _ :: u, v, i => by
    simp only [List.cons_append, crossed, Ev.text_chr, List.length_cons, crossed_append u v]
    congr 2; omega
  | .tg _ :: u, v, i => by simp only [List.cons_append, crossed, Ev.text_tg, crossed_append u v]

theorem crossed_tagEvs : ∀ (g : List Nat) (i : Nat), crossed i (tagEvs g) = g.map (·, i)
  | [], _ => rfl
  | t :: g, i => by
    show (t, i) :: crossed i (tagEvs g) = _
    rw [crossed_tagEvs g i]; rfl

theorem crossed_fst : ∀ (u : List Ev) (i : Nat), (crossed i u).map (·.1) = Ev.tgs u
  | [], _ => rfl
  | .chr _ _ :: u, i => crossed_fst u (i + 1)
  | .tg t :: u, i => by simp [crossed, Ev.tgs, crossed_fst u i]

theorem cross_eq : ∀ (g : List Nat) (trail : Matcher.Trail) (i : Nat),
    Matcher.cross trail g i = (g.map (·, i)).reverse ++ trail
  | [], _, _ => rfl
  | t :: g, trail, i => by
    show Matcher.cross ((t, i) :: trail) g i = _
    rw [cross_eq g]; simp

/-- Setting the offset of one tag. -/
def setAt (a : Caps) (x : Nat × Nat) : Caps := a.set! x.1 (some x.2)

theorem capsAfter_crossed : ∀ (u : List Ev) (cs : Caps) (i : Nat), capsAfter cs i u = (crossed i u).foldl setAt cs
  | [], _, _ => rfl
  | .chr _ _ :: u, cs, i => capsAfter_crossed u cs (i + 1)
  | .tg _ :: u, _, i => capsAfter_crossed u _ i

theorem setAt_foldl_comm (x : Nat × Nat) : ∀ (l : List (Nat × Nat)) (cs : Caps), x.1 ∉ l.map (·.1) →
    setAt (l.foldl setAt cs) x = l.foldl setAt (setAt cs x)
  | [], _, _ => rfl
  | y :: l, cs, h => by
    simp only [List.map_cons, List.mem_cons, not_or] at h
    simp only [List.foldl_cons]
    rw [setAt_foldl_comm x l _ h.2]
    congr 1
    simp only [setAt, Array.set!_eq_setIfInBounds]
    exact Array.setIfInBounds_comm _ _ (Ne.symm h.1)

/-- With each tag once, the order in which the offsets are written doesn't matter. -/
theorem foldl_reverse_setAt : ∀ (l : List (Nat × Nat)) (cs : Caps), (l.map (·.1)).Nodup →
    l.reverse.foldl setAt cs = l.foldl setAt cs
  | [], _, _ => rfl
  | x :: l, cs, h => by
    simp only [List.map_cons, List.nodup_cons] at h
    simp only [List.reverse_cons, List.foldl_append, List.foldl_cons, List.foldl_nil]
    rw [foldl_reverse_setAt l cs h.2, setAt_foldl_comm x l cs h.1]

/-- What the matcher keeps after reading `t`: one path to each live state, with the tags it crossed. -/
structure Kept (A : Auto) (t : List Char) (live : List (Nat × Matcher.Trail)) : Prop where
  sound : ∀ n trail, (n, trail) ∈ live → ∃ s ρ, n = Auto.stateNum s ∧ Pre A.edges s ρ ∧ Ev.text ρ = t ∧ trail = (crossed 0 ρ).reverse
  complete : ∀ s, Live A t s → ∃ trail, (Auto.stateNum s, trail) ∈ live
  nodup : (live.map (·.1)).Nodup

theorem Kept.start (A : Auto) : Kept A [] [(0, [])] := by
  refine ⟨fun n trail h => ?_, fun s h => ?_, by simp⟩
  · simp only [List.mem_singleton, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨none, [], rfl, .start, rfl, rfl⟩
  · rw [h.nil]; exact ⟨[], List.mem_singleton_self _⟩

theorem stateNum_le {A : Auto} (hv : A.OutInRange) {s : Option Nat} {ρ : List Ev} (h : Pre A.edges s ρ) :
    Auto.stateNum s ≤ A.size := by
  cases h with
  | start => exact Nat.zero_le _
  | step _ hq _ => exact hv _ _ _ hq

theorem Kept.step {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) (tags : Nat) {t : List Char}
    {live : List (Nat × Matcher.Trail)} (h : Kept A t live) (c : Char) :
    Kept A (t ++ [c]) ((Matcher.make A tags).step c.toNat t.length live) := by
  have hv : A.OutInRange := by rw [L.auto]; exact auto_outInRange B.core
  have hap : ∀ q, (A.sets.getD q []).Pairwise fun r r' => r.2 < r'.1 := by
    intro q
    rw [L.auto, auto_sets, Array.getD_eq_getD_getElem?]
    by_cases hq : q < B.core.sets.length
    · simp only [List.getElem?_toArray, List.getElem?_eq_getElem hq, Option.getD_some]
      exact L.apart _ (List.getElem_mem hq)
    · simp [List.getElem?_eq_none (Nat.le_of_not_lt hq)]
  rw [step_eq]
  constructor
  · intro n trail hm
    simp only [List.mem_reverse, List.mem_flatMap, List.mem_map, Prod.exists] at hm
    obtain ⟨n', trail', hl, q, g, hf, he⟩ := hm
    simp only [Prod.mk.injEq] at he
    obtain ⟨rfl, rfl⟩ := he
    obtain ⟨s, ρ, rfl, hρ, ht, rfl⟩ := h.sound n' trail' hl
    rw [make_next A tags s (stateNum_le hv hρ), mem_runsOf_find] at hf
    refine ⟨some q, _, rfl, .step hρ hf.1 hf.2, by simp [ht], ?_⟩
    rw [cross_eq, crossed_append, crossed_append, crossed_tagEvs, ht]
    simp [crossed]
  · intro s hs
    obtain ⟨q, rfl, hc, p, g, hp, hq⟩ := hs.inv
    obtain ⟨trail, hm⟩ := h.complete p hp
    obtain ⟨ρ, hρ, -⟩ := hp
    refine ⟨_, List.mem_reverse.mpr (List.mem_flatMap.mpr ⟨_, hm, List.mem_map.mpr ⟨(q, g), ?_, rfl⟩⟩)⟩
    show (q, g) ∈ ((Matcher.make A tags).next.getD (Auto.stateNum p) (Thunk.pure .leaf)).get.find c.toNat []
    rw [make_next A tags p (stateNum_le hv hρ), mem_runsOf_find]
    exact ⟨hq, hc⟩
  · rw [List.map_reverse, (List.reverse_perm _).nodup_iff, List.map_flatMap]
    refine List.pairwise_flatMap.mpr ⟨?_, ?_⟩
    · rintro ⟨n, trail⟩ hm
      obtain ⟨s, ρ, rfl, hρ, ht, -⟩ := h.sound n trail hm
      simp only
      rw [make_next A tags s (stateNum_le hv hρ)]
      have := nodup_runsOf_find (L.nodup_targets ⟨ρ, hρ, ht⟩) hap c.toNat
      refine List.pairwise_map.mpr (List.pairwise_map.mpr (List.Pairwise.imp ?_ (List.pairwise_map.mp this)))
      intro a b hab he
      exact hab (by simpa using he)
    · refine List.Pairwise.imp_of_mem ?_ (List.pairwise_map.mp h.nodup)
      rintro ⟨n, trail⟩ ⟨n', trail'⟩ hm hm' hne x hx y hy hxy
      subst hxy
      obtain ⟨s, ρ, rfl, hρ, ht, -⟩ := h.sound n trail hm
      obtain ⟨s', ρ', rfl, hρ', ht', -⟩ := h.sound n' trail' hm'
      simp only [List.mem_map, Prod.exists] at hx hy
      obtain ⟨_, _, ⟨q, g, hf, h1⟩, rfl⟩ := hx
      obtain ⟨_, _, ⟨q', g', hf', h2⟩, he⟩ := hy
      simp only [Prod.mk.injEq] at h1 h2
      have he : q' = q := by omega
      subst he
      rw [make_next A tags s (stateNum_le hv hρ), mem_runsOf_find] at hf
      rw [make_next A tags s' (stateNum_le hv hρ'), mem_runsOf_find] at hf'
      have hns := L.noStop s s' (mreach_of_live L.meets _ t rfl ⟨ρ, hρ, ht⟩ ⟨ρ', hρ', ht'⟩)
      have hss : (s != s') = true := bne_iff_ne.mpr fun e => hne (by rw [e])
      have hst : A.shareTarget s s' = true := (Auto.shareTarget_iff A s s').mpr
        ⟨q', Auto.mem_targets.mpr ⟨g, hf.1⟩, Auto.mem_targets.mpr ⟨g', hf'.1⟩⟩
      simp [Auto.stopsAt, hss, hst] at hns

/-- The paths kept are at most the width. -/
theorem Kept.length_le {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) {t : List Char}
    {live : List (Nat × Matcher.Trail)} (hk : Kept A t live) : live.length ≤ w := by
  have hw : 1 ≤ w := by rw [(patAuto_loads h).width]; exact one_le_degeneracy1 _ _
  by_cases ht : t = []
  · subst ht
    have : ∀ x ∈ live.map (·.1), x ∈ [0] := by
      intro x hx
      obtain ⟨⟨n, trail⟩, hm, rfl⟩ := List.mem_map.mp hx
      obtain ⟨s, ρ, rfl, hρ, ht, -⟩ := hk.sound n trail hm
      rw [hρ.text_none ht]; exact List.mem_singleton_self _
    have := List.Nodup.length_le_of_subset hk.nodup this
    simp only [List.length_map, List.length_singleton] at this
    omega
  · have hpos : ∀ x ∈ live.map (·.1), ∃ q, x = q + 1 ∧ Live A t (some q) := by
      intro x hx
      obtain ⟨⟨n, trail⟩, hm, rfl⟩ := List.mem_map.mp hx
      obtain ⟨s, ρ, rfl, hρ, ht', -⟩ := hk.sound n trail hm
      cases s with
      | none => cases hρ; exact absurd ht'.symm ht
      | some q => exact ⟨q, rfl, ρ, hρ, ht'⟩
    have := live_le_width h t ((live.map (·.1)).map (· - 1)) (by
      refine List.pairwise_map.mpr (List.Pairwise.imp_of_mem ?_ hk.nodup)
      intro a b ha hb hab he
      obtain ⟨p, rfl, -⟩ := hpos a ha
      obtain ⟨q, rfl, -⟩ := hpos b hb
      omega) (by
      intro x hx
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx
      obtain ⟨q, rfl, hq⟩ := hpos y hy
      exact hq)
    simpa using this

/-! ## The whole text -/

theorem go_sound' {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) (tags : Nat) :
    ∀ (u t : List Char) (live : List (Nat × Matcher.Trail)) (n : Nat) (trail : Matcher.Trail), Kept A t live →
      ((Matcher.make A tags).go u t.length live n).1 = some trail →
      ∃ v, Path A.edges none v ∧ Ev.text v = t ++ u ∧ trail = (crossed 0 v).reverse
  | [], t, live, n, trail, h, hg => by
    have hv : A.OutInRange := by rw [L.auto]; exact auto_outInRange B.core
    simp only [Matcher.go] at hg
    obtain ⟨⟨m, tr⟩, hm, hf⟩ := List.exists_of_findSome?_eq_some hg
    obtain ⟨s, ρ, rfl, hρ, ht, rfl⟩ := h.sound m tr hm
    simp only [make_final A tags s (stateNum_le hv hρ), Option.map_eq_some_iff] at hf
    obtain ⟨g, hgf, rfl⟩ := hf
    refine ⟨ρ ++ tagEvs g, hρ.path (.fin (List.mem_of_mem_head? hgf)), by simp [ht], ?_⟩
    rw [cross_eq, crossed_append, crossed_tagEvs, ht]; simp
  | c :: u, t, live, n, trail, h, hg => by
    have h' := h.step L tags c
    simp only [Matcher.go] at hg
    split at hg
    · cases hg
    · have hl : t.length + 1 = (t ++ [c]).length := by simp
      rw [hl] at hg
      obtain ⟨v, h1, h2, h3⟩ := go_sound' L tags u (t ++ [c]) _ _ trail h' hg
      exact ⟨v, h1, by simp [h2], h3⟩

theorem go_complete' {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) (tags : Nat) :
    ∀ (u t : List Char) (live : List (Nat × Matcher.Trail)) (n : Nat), Kept A t live →
      (∃ s v, Live A t s ∧ Path A.edges s v ∧ Ev.text v = u) → ((Matcher.make A tags).go u t.length live n).1 ≠ none
  | [], t, live, n, h, ⟨s, v, hs, hv, hu⟩ => by
    have hr : A.OutInRange := by rw [L.auto]; exact auto_outInRange B.core
    obtain ⟨trail, hm⟩ := h.complete s hs
    obtain ⟨ρ, hρ, -⟩ := hs
    cases hv with
    | @fin _ g hf =>
      simp only [Matcher.go, ne_eq, List.findSome?_eq_none_iff]
      intro hnone
      have := hnone _ hm
      simp only [make_final A tags s (stateNum_le hr hρ), Option.map_eq_none_iff, List.head?_eq_none_iff] at this
      have hf' : g ∈ A.finals s := hf
      rw [this] at hf'; exact absurd hf' List.not_mem_nil
    | step => simp at hu
  | c :: u, t, live, n, h, ⟨s, v, hs, hv, hu⟩ => by
    have h' := h.step L tags c
    cases hv with
    | fin => simp at hu
    | @step _ q g c' v' ho hk hv' =>
      simp only [Ev.text_append, Ev.text_tagEvs, Ev.text_chr, List.nil_append, List.cons.injEq] at hu
      obtain ⟨rfl, hu⟩ := hu
      have hq := hs.step ho hk
      obtain ⟨trail, hm⟩ := h'.complete _ hq
      simp only [Matcher.go]
      split
      · next hnil => rw [hnil] at hm; exact absurd hm List.not_mem_nil
      · have hl : t.length + 1 = (t ++ [c']).length := by simp
        rw [hl]
        exact go_complete' L tags u (t ++ [c']) _ _ h' ⟨some q, v', hq, hv', hu⟩

theorem go_steps {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (tags : Nat) :
    ∀ (u t : List Char) (live : List (Nat × Matcher.Trail)) (n : Nat), Kept A t live →
      ((Matcher.make A tags).go u t.length live n).2 ≤ n + 2 * w * u.length
  | [], _, _, _, _ => by simp [Matcher.go]
  | c :: u, t, live, n, hk => by
    have hk' := hk.step (patAuto_loads h) tags c
    have h1 := hk.length_le h
    have h2 := hk'.length_le h
    simp only [Matcher.go, List.length_cons, Nat.mul_succ]
    split
    · simp only; omega
    · have hl : t.length + 1 = (t ++ [c]).length := by simp
      rw [hl]
      have := go_steps h tags u (t ++ [c]) _ (n + live.length + ((Matcher.make A tags).step c.toNat t.length live).length) hk'
      omega

/-! ## The theorems -/

/-- Loading gets every automaton, with its width, from `patAuto`. -/
theorem autoOf_ok {B : Built} {unit off : Nat} {s s' : LoadSt FileSt} {r : Auto × Nat}
    (h : autoOf B unit off s = .ok r s') : patAuto B = .ok r := by
  cases hp : patAuto B with
  | ok r' => simp only [autoOf, hp] at h; cases h; rfl
  | error b => cases b <;> simp only [autoOf, hp] at h <;> cases h

/--
**The matcher that runs is the proven one**: for every pattern that loads,
`Matcher.run`, which looks targets up in trees of runs and keeps the tags of
a path in a shared list, gives for every text what `Auto.run` gives: no
match, or the same offsets of the captures.
-/
theorem run_eq_auto {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) :
    ((Matcher.make A B.tags).run t).1 = A.run B.tags t := by
  have L := patAuto_loads h
  have hread : ∀ v, Path A.edges none v ↔ Reads B.core.numbered v := by
    intro v; rw [L.auto]; exact (reads_iff_auto B.core L.stars v).symm
  have hsnd := go_sound' L B.tags t [] [(0, [])] 0
  have hcmp := go_complete' L B.tags t [] [(0, [])] 0 (Kept.start A)
  have hrun : ((Matcher.make A B.tags).run t).1 = ((Matcher.make A B.tags).go t 0 [(0, [])] 0).1.map
      fun trail => trail.foldl setAt (Array.replicate (2 * B.tags) none) := rfl
  rw [hrun]
  cases ha : A.run B.tags t with
  | none =>
    cases hg : ((Matcher.make A B.tags).go t 0 [(0, [])] 0).1 with
    | none => rfl
    | some trail =>
      obtain ⟨v, h1, h2, -⟩ := hsnd trail (Kept.start A) hg
      exact absurd ha (run_complete A B.tags t ⟨v, h1, by simpa using h2⟩)
  | some cs =>
    obtain ⟨u, hu, hut, rfl⟩ := run_sound A B.tags t cs ha
    cases hg : ((Matcher.make A B.tags).go t 0 [(0, [])] 0).1 with
    | none => exact absurd hg (hcmp ⟨none, u, .start A, hu, hut⟩)
    | some trail =>
      obtain ⟨v, h1, h2, rfl⟩ := hsnd trail (Kept.start A) hg
      obtain rfl := L.unambiguous u v ((hread u).mp hu) ((hread v).mp h1) (by rw [hut]; simpa using h2.symm)
      have hnd : ((crossed 0 u).map (·.1)).Nodup := by
        rw [crossed_fst]
        refine (tagEvents_nodup ?_).sublist (reads_tgs_sublist ((hread u).mp hu) ((starsUntagged_numbered B.core).mpr L.stars))
        rw [tagList_numbered]; exact L.tagsNodup
      rw [Option.map_some, foldl_reverse_setAt _ _ hnd, capsAfter_crossed]

/-- **`s is p` holds exactly for the texts that `p` accepts** (rules.md §5.5), for every pattern that loads. -/
theorem run_accepts {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) :
    ((Matcher.make A B.tags).run t).1 ≠ none ↔ Accepts B.core t := by
  rw [run_eq_auto h]; exact patAuto_accepts h B.tags t

/-- **The captures are those of the text's one reading** (rules.md §5.5 "Captures"), for every pattern that loads. -/
theorem run_captures_eq {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) (cs : Caps)
    (hr : ((Matcher.make A B.tags).run t).1 = some cs) (u : List Ev) (hu : Reads B.core.numbered u) (ht : Ev.text u = t) :
    cs = capsOf B.tags u := by
  have L := patAuto_loads h
  rw [run_eq_auto h, L.auto] at hr
  exact run_captures B.core L.stars B.tags L.tagsNodup L.tagsLt L.unambiguous t cs hr u hu ht

/-- The paths the matcher keeps after `t`. -/
def Matcher.after (m : Matcher) (t : List Char) : List (Nat × Matcher.Trail) :=
  (t.foldl (fun (s : List (Nat × Matcher.Trail) × Nat) c => (m.step c.toNat s.2 s.1, s.2 + 1)) ([(0, [])], 0)).1

theorem after_kept {B : Built} {A : Auto} {w : Nat} (L : Loads B A w) (tags : Nat) (t : List Char) :
    Kept A t ((Matcher.make A tags).after t) := by
  have key : ∀ (u t : List Char) (live : List (Nat × Matcher.Trail)), Kept A t live →
      Kept A (t ++ u) (u.foldl (fun (s : List (Nat × Matcher.Trail) × Nat) c =>
        ((Matcher.make A tags).step c.toNat s.2 s.1, s.2 + 1)) (live, t.length)).1 := by
    intro u
    induction u with
    | nil => intro t live h; simpa using h
    | cons c u ih =>
      intro t live h
      have := ih (t ++ [c]) _ (h.step L tags c)
      simpa using this
  have := key t [] _ (Kept.start A)
  rw [List.nil_append] at this
  exact this

/-- **The matcher keeps at most *width* paths** (rules.md §9.6), one for each live state, after every text. -/
theorem run_live_le {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) :
    ((Matcher.make A B.tags).after t).length ≤ w ∧
      ∀ n, n ∈ ((Matcher.make A B.tags).after t).map (·.1) ↔ ∃ s, n = Auto.stateNum s ∧ Live A t s := by
  have hk := after_kept (patAuto_loads h) B.tags t
  refine ⟨hk.length_le h, fun n => ⟨fun hn => ?_, ?_⟩⟩
  · obtain ⟨⟨m, trail⟩, hm, rfl⟩ := List.mem_map.mp hn
    obtain ⟨s, ρ, he, hρ, ht, -⟩ := hk.sound m trail hm
    exact ⟨s, he, ρ, hρ, ht⟩
  · rintro ⟨s, rfl, hs⟩
    obtain ⟨trail, hm⟩ := hk.complete s hs
    exact List.mem_map.mpr ⟨_, hm, rfl⟩

/--
**Matching takes at most twice the width for each character** (rules.md
§7.5): the steps `Matcher.run` counts, one for each live state looked up and
one for each target entered, for every pattern that loads and every text.
-/
theorem run_steps_le {B : Built} {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) (t : List Char) :
    ((Matcher.make A B.tags).run t).2 ≤ 2 * w * t.length := by
  have := go_steps h B.tags t [] [(0, [])] 0 (Kept.start A)
  simpa [Matcher.run] using this

end Haus.Compiled
