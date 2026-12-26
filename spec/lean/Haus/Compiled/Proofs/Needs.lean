import Haus.Compiled.Proofs.Compile

/-!
# What a condition needs, and how it runs (rules.md §7.2, §9.4)

A condition runs the operations its value needs that nothing before it did
(`segment_ok`), renumbered (`cond_ok`). `run_ops`: done in that order, each
puts in its place the value the program has for it, and takes the steps of
rules.md §7.4 and §7.5: one, and one for each character it reads.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- The value `v` is an operation. -/
def Prog.IsOp (P : Prog) (v : Nat) (o : Op) : Prop := v < P.vals.size ∧ P.vals[v]!.key = .op o

/-- What `segment` has while it looks: `seen0` are the operations needed before. -/
structure Seg (P : Prog) (seen0 : Array Bool) (root : Nat) (todo : List Nat) (found : Array Nat) (seen : Array Bool) : Prop where
  size : seen.size = P.vals.size
  bound : ∀ v ∈ todo, v < P.vals.size
  mem : ∀ v : Nat, seen[v]! = true ↔ seen0[v]! = true ∨ v ∈ found
  ops : ∀ v ∈ found, ∃ o, P.IsOp v o ∧ seen0[v]! = false
  nodup : found.toList.Nodup
  closed : ∀ v ∈ found, ∀ o, P.vals[v]!.key = .op o → ∀ a ∈ o.operands, ∀ o', P.vals[a]!.key = .op o' → seen[a]! = true ∨ a ∈ todo
  whole : ∀ o, P.vals[root]!.key = .op o → seen[root]! = true ∨ root ∈ todo
  within : ∀ L : Key → Prop, Within P L root → (∀ v ∈ todo, Within P L v) ∧ ∀ v ∈ found, Within P L v

theorem Within.kids {P : Prog} {L : Key → Prop} {v : Nat} {o : Op} (h : Within P L v) (hk : P.vals[v]!.key = .op o) :
    ∀ a ∈ o.operands, Within P L a := by
  cases h with
  | op _ h1 h2 => rw [hk] at h1; cases h1; exact h2
  | arg _ h1 _ | cap _ h1 _ | num _ h1 | str _ h1 => rw [hk] at h1; cases h1

theorem segmentLoop_ok {σ : Type} {D : FileSt} {P : Prog} (hP : ProgOk D P) {seen0 : Array Bool} {root : Nat} : ∀ (n : Nat) {todo : List Nat} {found found' : Array Nat}
    {seen seen' : Array Bool} {t t' : LoadSt σ}, Seg P seen0 root todo found seen →
    segmentLoop P n todo found seen t = .ok (found', seen') t' → Seg P seen0 root [] found' seen' ∧ t'.data = t.data := by
  intro n
  induction n with
  | zero =>
    intro todo found found' seen seen' t t' h hr
    cases todo with
    | nil => unfold segmentLoop at hr; obtain ⟨h1, rfl⟩ := pure_ok hr; cases h1; exact ⟨h, rfl⟩
    | cons v todo => unfold segmentLoop at hr; cases hr
  | succ n ih =>
    intro todo found found' seen seen' t t' h hr
    cases todo with
    | nil => unfold segmentLoop at hr; obtain ⟨h1, rfl⟩ := pure_ok hr; cases h1; exact ⟨h, rfl⟩
    | cons v todo =>
      unfold segmentLoop at hr
      obtain ⟨_, t1, h1, h2⟩ := bind_ok hr
      have e1 := tick_ok h1
      have hv := h.bound v List.mem_cons_self
      -- A value that needs nothing more.
      have skip : (∀ o, P.vals[v]!.key = .op o → seen[v]! = true) → Seg P seen0 root todo found seen := by
        intro hs
        refine ⟨h.size, fun w hw => h.bound w (List.mem_cons_of_mem _ hw), h.mem, h.ops, h.nodup, fun w hw o ho a ha o' ho' => ?_, fun o ho => ?_,
          fun L hL => ⟨fun w hw => (h.within L hL).1 w (List.mem_cons_of_mem _ hw), (h.within L hL).2⟩⟩
        · rcases h.closed w hw o ho a ha o' ho' with h3 | h3
          · exact .inl h3
          · rcases List.mem_cons.mp h3 with rfl | h3
            · exact .inl (hs _ ho')
            · exact .inr h3
        · rcases h.whole o ho with h3 | h3
          · exact .inl h3
          · rcases List.mem_cons.mp h3 with rfl | h3
            · exact .inl (hs _ ho)
            · exact .inr h3
      by_cases hs : seen[v]! = true
      · rw [ite_eq_left hs] at h2
        obtain ⟨a, b⟩ := ih (skip fun _ _ => hs) h2; exact ⟨a, b.trans e1⟩
      · rw [ite_eq_right hs] at h2
        cases hk : P.vals[v]!.key with
        | op o =>
          rw [hk] at h2
          have hs' : seen[v]! = false := by simpa using hs
          have hnew : ¬ (seen0[v]! = true ∨ v ∈ found) := fun h' => hs ((h.mem v).mpr h')
          have hset : ∀ w : Nat, (seen.set! v true)[w]! = true ↔ w = v ∨ seen[w]! = true := by
            intro w
            by_cases hw : v = w
            · subst hw; rw [getElem!_set_eq (by rw [h.size]; exact hv)]; simp
            · rw [getElem!_set_ne hw]; simp [Ne.symm hw]
          have hkid := hP.operand hv hk
          have big : ∀ a o', a ∈ o.operands → P.vals[a]!.key = .op o' → (seen.set! v true)[a]! = true ∨
              a ∈ (o.operands.filter fun a => !(seen)[a]!).reverse ++ todo := by
            intro a o' ha _
            by_cases h3 : seen[a]! = true
            · exact .inl ((hset a).mpr (.inr h3))
            · exact .inr (List.mem_append_left _ (List.mem_reverse.mpr (List.mem_filter.mpr ⟨ha, by simpa using h3⟩)))
          refine (fun (g : Seg P seen0 root ((o.operands.filter fun a => !seen[a]!).reverse ++ todo) (found.push v) (seen.set! v true)) =>
            (fun ⟨a, b⟩ => ⟨a, b.trans e1⟩ : _ ∧ _ → _) (ih g h2)) ?_
          refine ⟨by simp [h.size], fun w hw => ?_, fun w => ?_, fun w hw => ?_, ?_, fun w hw o1 ho1 a ha o' ho' => ?_, fun o1 ho1 => ?_, fun L hL => ⟨fun w hw => ?_, fun w hw => ?_⟩⟩
          · rcases List.mem_append.mp hw with hw | hw
            · exact Nat.lt_trans (hkid w (List.mem_filter.mp (List.mem_reverse.mp hw)).1) hv
            · exact h.bound w (List.mem_cons_of_mem _ hw)
          · rw [hset, h.mem, Array.mem_push]
            constructor
            · rintro (h3 | h3 | h3)
              · exact .inr (.inr h3)
              · exact .inl h3
              · exact .inr (.inl h3)
            · rintro (h3 | h3 | h3)
              · exact .inr (.inl h3)
              · exact .inr (.inr h3)
              · exact .inl h3
          · rcases Array.mem_push.mp hw with hw | rfl
            · exact h.ops w hw
            · exact ⟨o, ⟨hv, hk⟩, by simpa using fun h3 => hnew (.inl h3)⟩
          · rw [Array.toList_push]
            refine List.nodup_append.mpr ⟨h.nodup, by simp, fun a ha b hb => ?_⟩
            rw [List.mem_singleton] at hb; subst hb
            rintro rfl; exact hnew (.inr (Array.mem_toList_iff.mp ha))
          · rcases Array.mem_push.mp hw with hw | rfl
            · rcases h.closed w hw o1 ho1 a ha o' ho' with h3 | h3
              · exact .inl ((hset a).mpr (.inr h3))
              · rcases List.mem_cons.mp h3 with rfl | h3
                · exact .inl ((hset _).mpr (.inl rfl))
                · exact .inr (List.mem_append_right _ h3)
            · rw [hk] at ho1; cases ho1; exact big a o' ha ho'
          · rcases h.whole o1 ho1 with h3 | h3
            · exact .inl ((hset _).mpr (.inr h3))
            · rcases List.mem_cons.mp h3 with rfl | h3
              · exact .inl ((hset _).mpr (.inl rfl))
              · exact .inr (List.mem_append_right _ h3)
          · rcases List.mem_append.mp hw with hw | hw
            · exact ((h.within L hL).1 v List.mem_cons_self).kids hk w (List.mem_filter.mp (List.mem_reverse.mp hw)).1
            · exact (h.within L hL).1 w (List.mem_cons_of_mem _ hw)
          · rcases Array.mem_push.mp hw with hw | rfl
            · exact (h.within L hL).2 w hw
            · exact (h.within L hL).1 w List.mem_cons_self
        | _ =>
          rw [hk] at h2
          obtain ⟨a, b⟩ := ih (skip fun o ho => by rw [hk] at ho; cases ho) h2; exact ⟨a, b.trans e1⟩

/-- What `segment` gives: the operations found, in order, and `seen` with them. -/
structure Needed (P : Prog) (seen0 : Array Bool) (root : Nat) (found : Array Nat) (seen : Array Bool) : Prop where
  size : seen.size = P.vals.size
  mem : ∀ v : Nat, seen[v]! = true ↔ seen0[v]! = true ∨ v ∈ found
  ops : ∀ v ∈ found, ∃ o, P.IsOp v o ∧ seen0[v]! = false
  sorted : found.toList.Pairwise (· < ·)
  closed : ∀ v ∈ found, ∀ o, P.vals[v]!.key = .op o → ∀ a ∈ o.operands, ∀ o', P.vals[a]!.key = .op o' → seen[a]! = true
  whole : ∀ o, P.vals[root]!.key = .op o → seen[root]! = true
  within : ∀ L : Key → Prop, Within P L root → ∀ v ∈ found, Within P L v

theorem segment_ok {σ : Type} {D : FileSt} {P : Prog} (hP : ProgOk D P) {seen0 seen : Array Bool} {root : Nat} {found : Array Nat}
    {t t' : LoadSt σ} (hs : seen0.size = P.vals.size) (hr : root < P.vals.size)
    (h : segment P seen0 root t = .ok (found, seen) t') : Needed P seen0 root found seen ∧ t'.data = t.data := by
  unfold segment at h
  obtain ⟨⟨f, s⟩, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, t2, ht, h2⟩ := bind_ok h2
  obtain ⟨h3, rfl⟩ := pure_ok h2
  cases h3
  rw [tick_ok ht]
  obtain ⟨g, e⟩ := segmentLoop_ok hP (seen0 := seen0) (root := root) _
    ⟨hs, by simpa using hr, by simp, by simp, by simp, by simp, fun _ _ => .inr (by simp), fun L hL => ⟨by simpa using hL, by simp⟩⟩ h1
  have hm : ∀ v, v ∈ (f.toList.mergeSort (· ≤ ·)).toArray ↔ v ∈ f := by
    intro v; rw [List.mem_toArray, List.mem_mergeSort, Array.mem_toList_iff]
  refine ⟨⟨g.size, fun v => by rw [hm]; exact g.mem v, fun v hv => g.ops v ((hm v).mp hv), ?_, fun v hv o ho a ha o' ho' => ?_, fun o ho => ?_,
    fun L hL v hv => (g.within L hL).2 v ((hm v).mp hv)⟩, e⟩
  · have h1 : (f.toList.mergeSort (· ≤ ·)).Pairwise (· ≤ ·) := by
      have := List.pairwise_mergeSort (le := fun a b : Nat => decide (a ≤ b)) (by simp; omega) (by simp; omega) f.toList
      simpa using this
    have h2 : (f.toList.mergeSort (· ≤ ·)).Nodup := (List.mergeSort_perm f.toList _).nodup_iff.mpr g.nodup
    exact (h1.and h2).imp fun ⟨a, b⟩ => by omega
  · exact (g.closed v ((hm v).mp hv) o ho a ha o' ho').resolve_right (by simp)
  · exact (g.whole o ho).resolve_right (by simp)

theorem growSeen_ok (seen : Array Bool) (n : Nat) (h : seen.size ≤ n) : (growSeen seen n).size = n ∧ ∀ v : Nat, (growSeen seen n)[v]! = seen[v]! := by
  unfold growSeen
  have key : ∀ (l : List Nat) (s : Array Bool), (l.foldl (fun s _ => s.push false) s).size = s.size + l.length ∧
      ∀ v : Nat, (l.foldl (fun s _ => s.push false) s)[v]! = s[v]! := by
    intro l
    induction l with
    | nil => intro s; exact ⟨rfl, fun _ => rfl⟩
    | cons a l ih =>
      intro s
      obtain ⟨h1, h2⟩ := ih (s.push false)
      refine ⟨by rw [List.foldl_cons, h1, Array.size_push, List.length_cons]; omega, fun v => ?_⟩
      rw [List.foldl_cons, h2]
      by_cases hv : v < s.size
      · exact getElem!_push_lt hv
      · rw [Array.getElem!_eq_getD, Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getD_eq_getD_getElem?, Array.getElem?_push]
        split
        · next h => subst h; simp
        · rfl
  obtain ⟨h1, h2⟩ := key (List.range (n - seen.size)) seen
  exact ⟨by rw [h1, List.length_range]; omega, h2⟩

/-! ## Places -/

/-- Each value placed has a place of its own, which starts with its value if it is a literal. -/
structure PlacedOk (vals : Array VInfo) (p : Placed) : Prop where
  get : ∀ (v : Nat) i, p.place[v]? = some i → i < p.init.size ∧ p.init[i]! = vals[v]!.const.getD .absent
  inj : ∀ (v w : Nat) i, p.place[v]? = some i → p.place[w]? = some i → v = w

/-- Places are only added. -/
structure Placed.Le (p q : Placed) : Prop where
  place : ∀ (v : Nat) i, p.place[v]? = some i → q.place[v]? = some i
  init : ∀ i, i < p.init.size → q.init[i]! = p.init[i]!
  size : p.init.size ≤ q.init.size

theorem Placed.Le.refl (p : Placed) : p.Le p := ⟨fun _ _ h => h, fun _ _ => rfl, Nat.le_refl _⟩
theorem Placed.Le.trans {p q r : Placed} (h : p.Le q) (h' : q.Le r) : p.Le r :=
  ⟨fun v i hv => h'.place v i (h.place v i hv), fun i hi => (h'.init i (Nat.lt_of_lt_of_le hi h.size)).trans (h.init i hi),
    Nat.le_trans h.size h'.size⟩

/-- The value `v` has a place. -/
def Placed.Has (p : Placed) (v : Nat) : Prop := ∃ i, p.place[v]? = some i

theorem Placed.Has.le {p q : Placed} (h : p.Le q) {v : Nat} (hv : p.Has v) : q.Has v := by
  obtain ⟨i, hi⟩ := hv; exact ⟨i, h.place v i hi⟩

theorem Placed.at_eq {p : Placed} {v i : Nat} (h : p.place[v]? = some i) : p.at v = i := by
  rw [Placed.at, Std.HashMap.getD_eq_getD_getElem?, h]; rfl

theorem Placed.at_le {p q : Placed} (h : p.Le q) {v : Nat} (hv : p.Has v) : q.at v = p.at v := by
  obtain ⟨i, hi⟩ := hv; rw [Placed.at_eq hi, Placed.at_eq (h.place v i hi)]

theorem put_ok {vals : Array VInfo} {p : Placed} (h : PlacedOk vals p) (v : Nat) :
    PlacedOk vals (p.put vals v) ∧ p.Le (p.put vals v) ∧ (p.put vals v).Has v := by
  unfold Placed.put
  split
  · next hc =>
    refine ⟨h, .refl _, ?_⟩
    rw [Std.HashMap.contains_eq_isSome_getElem?, Option.isSome_iff_exists] at hc; exact hc
  · next hc =>
    have hn : p.place[v]? = none := by
      rw [Std.HashMap.contains_eq_isSome_getElem?] at hc; simpa using hc
    refine ⟨⟨fun w i hw => ?_, fun w w' i hw hw' => ?_⟩, ⟨fun w i hw => ?_, fun i hi => getElem!_push_lt hi, by simp⟩, p.init.size, by simp⟩
    · dsimp only at hw ⊢
      rw [Std.HashMap.getElem?_insert] at hw
      split at hw
      · next he => rw [beq_iff_eq] at he; subst he; cases hw; exact ⟨by simp, getElem!_push_eq⟩
      · obtain ⟨h1, h2⟩ := h.get w i hw
        exact ⟨by simp; omega, (getElem!_push_lt h1).trans h2⟩
    · dsimp only at hw hw'
      rw [Std.HashMap.getElem?_insert] at hw hw'
      split at hw <;> split at hw'
      · next a b => rw [beq_iff_eq] at a b; exact a.symm.trans b
      · cases hw; have := (h.get _ _ hw').1; omega
      · cases hw'; have := (h.get _ _ hw).1; omega
      · exact h.inj w w' i hw hw'
    · dsimp only
      rw [Std.HashMap.getElem?_insert]
      split
      · next he => rw [beq_iff_eq] at he; subst he; rw [hn] at hw; cases hw
      · exact hw

theorem puts_ok {vals : Array VInfo} : ∀ (vs : List Nat) {p : Placed}, PlacedOk vals p →
    PlacedOk vals (vs.foldl (Placed.put vals) p) ∧ p.Le (vs.foldl (Placed.put vals) p) ∧ ∀ v ∈ vs, (vs.foldl (Placed.put vals) p).Has v := by
  intro vs
  induction vs with
  | nil => intro p h; exact ⟨h, .refl _, by simp⟩
  | cons v vs ih =>
    intro p h
    obtain ⟨h1, h2, h3⟩ := put_ok h v
    obtain ⟨h4, h5, h6⟩ := ih h1
    refine ⟨h4, h2.trans h5, fun w hw => ?_⟩
    rcases List.mem_cons.mp hw with rfl | hw
    · exact h3.le h5
    · exact h6 w hw

/-- An operation renumbered. -/
def ropAt (vals : Array VInfo) (q : Placed) (v : Nat) : ROp := { dst := q.at v, op := (opAt vals v).map q.at }

/-- The operations among `vs` that aren't worked out when the schema is loaded. -/
def live (vals : Array VInfo) (vs : List Nat) : List Nat := vs.filter fun v => vals[v]!.const.isNone

theorem map_congr {f g : Nat → Nat} {o : Op} (h : ∀ a ∈ o.operands, f a = g a) : o.map f = o.map g := by
  cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h <;>
    simp only [Op.map, h]

theorem ops_ok {vals : Array VInfo} : ∀ (vs : List Nat) {p p' : Placed} {ops ops' : Array ROp}, PlacedOk vals p →
    (∀ v ∈ vs, ∃ o, vals[v]!.key = .op o) → vs.foldl (Placed.op vals) (p, ops) = (p', ops') →
    PlacedOk vals p' ∧ p.Le p' ∧ (∀ v ∈ live vals vs, p'.Has v ∧ ∀ a ∈ (opAt vals v).operands, p'.Has a) ∧
      ∀ q, p'.Le q → ops'.toList = ops.toList ++ (live vals vs).map (ropAt vals q) := by
  intro vs
  induction vs with
  | nil => intro p p' ops ops' h _ hf; cases hf; exact ⟨h, .refl _, by simp [live], by simp [live]⟩
  | cons v vs ih =>
    intro p p' ops ops' h ho hf
    obtain ⟨o, hk⟩ := ho v List.mem_cons_self
    rw [List.foldl_cons] at hf
    cases hc : vals[v]!.const with
    | some c =>
      have e : Placed.op vals (p, ops) v = (p, ops) := by unfold Placed.op; rw [hc]; rfl
      rw [e] at hf
      have e2 : live vals (v :: vs) = live vals vs := by simp [live, hc]
      rw [e2]
      exact ih h (fun w hw => ho w (List.mem_cons_of_mem _ hw)) hf
    | none =>
      have hoa : opAt vals v = o := by rw [opAt, hk]
      obtain ⟨a1, a2, a3⟩ := puts_ok (vals := vals) o.operands h
      obtain ⟨b1, b2, b3⟩ := put_ok a1 v
      have e : Placed.op vals (p, ops) v = ((o.operands.foldl (Placed.put vals) p).put vals v,
          ops.push { dst := ((o.operands.foldl (Placed.put vals) p).put vals v).at v, op := o.map ((o.operands.foldl (Placed.put vals) p).put vals v).at }) := by
        unfold Placed.op; rw [hc, hk]; rfl
      rw [e] at hf
      generalize (o.operands.foldl (Placed.put vals) p).put vals v = p1 at *
      obtain ⟨c1, c2, c3, c4⟩ := ih b1 (fun w hw => ho w (List.mem_cons_of_mem _ hw)) hf
      have e2 : live vals (v :: vs) = v :: live vals vs := by simp [live, hc]
      have hop : ∀ a ∈ o.operands, p1.Has a := fun a ha => (a3 a ha).le b2
      refine ⟨c1, (a2.trans b2).trans c2, fun w hw => ?_, fun q hq => ?_⟩
      · rw [e2] at hw
        rcases List.mem_cons.mp hw with rfl | hw
        · rw [hoa]; exact ⟨b3.le c2, fun a ha => (hop a ha).le c2⟩
        · exact c3 w hw
      · rw [c4 q hq, e2, Array.toList_push, List.append_assoc, List.map_cons]
        have hle := c2.trans hq
        simp only [ropAt, hoa, Placed.at_le hle b3, List.singleton_append]
        rw [map_congr fun a ha => (Placed.at_le hle (hop a ha)).symm]

theorem cond_ok {vals : Array VInfo} {p p' : Placed} {r : Root} {msg : Option String} {floats : Array Nat} {rc : RCond} (h : PlacedOk vals p)
    (ho : ∀ v ∈ r.1, ∃ o, vals[v]!.key = .op o) (hc : p.cond vals r msg floats = (p', rc)) :
    PlacedOk vals p' ∧ p.Le p' ∧ p'.Has r.2 ∧ (∀ v ∈ live vals r.1.toList, p'.Has v ∧ ∀ a ∈ (opAt vals v).operands, p'.Has a) ∧
      rc.msg = msg ∧ rc.floats = floats.map p'.at ∧
      ∀ q, p'.Le q → rc.ops.toList = (live vals r.1.toList).map (ropAt vals q) ∧ rc.root = q.at r.2 := by
  unfold Placed.cond at hc
  dsimp only at hc
  obtain ⟨a1, a2, a3⟩ := put_ok h r.2
  rw [← Array.foldl_toList] at hc
  cases hf : r.1.toList.foldl (Placed.op vals) (p.put vals r.2, #[]) with
  | mk p1 ops =>
  rw [hf] at hc
  cases hc
  obtain ⟨b1, b2, b3, b4⟩ := ops_ok r.1.toList a1 (fun v hv => ho v (Array.mem_toList_iff.mp hv)) hf
  refine ⟨b1, a2.trans b2, a3.le b2, b3, rfl, rfl, fun q hq => ⟨by simpa using b4 q hq, (Placed.at_le hq (a3.le b2)).symm⟩⟩

/-! ## Running -/

theorem run_map {sets : Array PSet} {get : Nat → V} {f : Nat → Nat} (o : Op) : (o.map f).run sets get = o.run sets fun a => get (f a) := by
  cases o <;> rfl

theorem chars_map {get : Nat → V} {f : Nat → Nat} (o : Op) : (o.map f).chars get = o.chars fun a => get (f a) := by
  cases o with
  | len _ arg => cases arg <;> rfl
  | _ => rfl

theorem weight_map {f : Nat → Nat} (o : Op) : (o.map f).weight = o.weight := by
  cases o <;> rfl

theorem perChar_map {f : Nat → Nat} (o : Op) : (o.map f).perChar = o.perChar := by
  cases o <;> rfl

theorem chars_congr {get get' : Nat → V} {o : Op} (h : ∀ a ∈ o.operands, get a = get' a) : o.chars get = o.chars get' := by
  cases o <;> simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at h <;>
    simp only [Op.chars, Op.operands, List.foldl_cons, List.foldl_nil, h]

/-- The places of the values `G` hold what the program has for them. -/
def InPlace (q : Placed) (vs : Array V) (sem : Array V) (G : Nat → Prop) : Prop :=
  ∀ v i, G v → q.place[v]? = some i → vs[i]! = sem[v]!

/-- The steps of an operation: what it counts as, and those for each character it reads (rules.md §7.4, §7.5). -/
def opSteps (vals : Array VInfo) (sem : Array V) (v : Nat) : Nat := (opAt vals v).weight + (opAt vals v).perChar * (opAt vals v).chars (sem[·]!)

/--
Operations done in order, each after its operands: every one puts in its
place what the program has for it, `sem`, and takes its steps.
-/
theorem run_ops {vals : Array VInfo} {q : Placed} (hq : PlacedOk vals q) {sets : Array PSet} {sem : Array V} :
    ∀ (l : List Nat) {G : Nat → Prop} {vs : Array V} {n : Nat}, vs.size = q.init.size → InPlace q vs sem G →
      (∀ v ∈ l, q.Has v ∧ (∀ a ∈ (opAt vals v).operands, q.Has a) ∧ sem[v]! = (opAt vals v).run sets (sem[·]!)) →
      (∀ l1 v l2, l = l1 ++ v :: l2 → ∀ a ∈ (opAt vals v).operands, G a ∨ a ∈ l1) →
      ∃ vs', (l.map (ropAt vals q)).foldl (ROp.run sets) (vs, n) = (vs', n + (l.map (opSteps vals sem)).sum) ∧
        vs'.size = q.init.size ∧ InPlace q vs' sem fun v => G v ∨ v ∈ l := by
  intro l
  induction l with
  | nil => intro G vs n hs hG _ _; exact ⟨vs, by simp, hs, fun v i hv => hG v i (by simpa using hv)⟩
  | cons v l ih =>
    intro G vs n hs hG hl hord
    obtain ⟨⟨i, hi⟩, h2, h3⟩ := hl v List.mem_cons_self
    have hget : ∀ a ∈ (opAt vals v).operands, vs[q.at a]! = sem[a]! := by
      intro a ha
      obtain ⟨j, hj⟩ := h2 a ha
      rw [Placed.at_eq hj]
      exact hG a j ((hord [] v l rfl a ha).resolve_right (by simp)) hj
    have hstep : ROp.run sets (vs, n) (ropAt vals q v) = (vs.set! i sem[v]!, n + opSteps vals sem v) := by
      simp only [ROp.run, ropAt, run_map, chars_map, weight_map, perChar_map, Placed.at_eq hi, opSteps, h3]
      rw [run_congr hget, chars_congr hget]
    have hilt := (hq.get v i hi).1
    have hG' : InPlace q (vs.set! i sem[v]!) sem fun w => G w ∨ w = v := by
      intro w j hw hj
      by_cases hij : i = j
      · subst hij
        rw [getElem!_set_eq (by rw [hs]; exact hilt), hq.inj v w i hi hj]
      · rw [getElem!_set_ne hij]
        rcases hw with hw | rfl
        · exact hG w j hw hj
        · rw [hi] at hj; cases hj; exact absurd rfl hij
    obtain ⟨vs', k1, k2, k3⟩ := ih (n := n + opSteps vals sem v) (by simpa using hs) hG' (fun w hw => hl w (List.mem_cons_of_mem _ hw))
      (fun l1 w l2 he a ha => by
        rcases hord (v :: l1) w l2 (by rw [he]; rfl) a ha with h4 | h4
        · exact .inl (.inl h4)
        · rcases List.mem_cons.mp h4 with rfl | h4
          · exact .inl (.inr rfl)
          · exact .inr h4)
    refine ⟨vs', ?_, k2, fun w j hw => k3 w j ?_⟩
    · rw [List.map_cons, List.foldl_cons, hstep, k1, List.map_cons, List.sum_cons, Nat.add_assoc]
    · rcases hw with hw | hw
      · exact .inl (.inl hw)
      · rcases List.mem_cons.mp hw with rfl | hw
        · exact .inl (.inr rfl)
        · exact .inr hw

end Haus.Compiled
