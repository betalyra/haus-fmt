import Haus.Compiled.Types
import Haus.Compiled.Proofs.Work

/-!
# Where names end (core §9.9, §14)

`follow` answers every node (`follow_ok`): its answer is what `Followed` says,
one rule for each kind of node, and no loop ends by its fuel. Its work is at
most four steps for each node, whether it ends or finds a recursion that
nothing guards (`follow_pays`).
-/

namespace Haus.Compiled
open Haus

/-- The answer for a node, by what the answers of the nodes it needs are. -/
inductive Followed (R : Resolved) (thru : Bool) : Nat → Follow → Prop
  | param {v i : Nat} : R.nodes[v]! = .param i → Followed R thru v { node := v, param := some i }
  | ends {v d : Nat} {args : Array Nat} {f : Follow} : R.nodes[v]! = .named d args → Followed R thru R.defs[d]!.root f → f.param = none → Followed R thru v f
  | arg {v d i : Nat} {args : Array Nat} {f g : Follow} : R.nodes[v]! = .named d args → Followed R thru R.defs[d]!.root f → f.param = some i →
      Followed R thru args[i]! g → Followed R thru v { g with secrets := sat (g.secrets + f.secrets) }
  | secret {v a : Nat} {g : Follow} : thru = true → R.nodes[v]! = .wrap .secret a → Followed R thru a g → Followed R thru v { g with secrets := sat (g.secrets + 1) }
  | here {v : Nat} : (∀ i, R.nodes[v]! ≠ .param i) → (∀ d args, R.nodes[v]! ≠ .named d args) → (thru = true → ∀ a, R.nodes[v]! ≠ .wrap .secret a) →
      Followed R thru v { node := v }

/-- The nodes that names lead to are there. -/
structure Resolved.Bounded (R : Resolved) : Prop where
  named : ∀ v d args, v < R.nodes.size → R.nodes[v]! = .named d args → R.defs[d]!.root < R.nodes.size ∧ ∀ a ∈ args, a < R.nodes.size
  wrap : ∀ v w a, v < R.nodes.size → R.nodes[v]! = .wrap w a → a < R.nodes.size

/-- How many nodes aren't looked at. -/
def FollowSt.new (s : FollowSt) : Nat := s.state.count 0

/-- What holds while the nodes `stack` are followed. -/
structure FollowSt.Ok (R : Resolved) (thru : Bool) (s : FollowSt) (stack : List Nat) : Prop where
  out : s.out.size = R.nodes.size
  state : s.state.size = R.nodes.size
  done : ∀ v : Nat, v < R.nodes.size → s.state[v]! = 2 → Followed R thru v s.out[v]!
  open_ : ∀ v : Nat, v < R.nodes.size → s.state[v]! = 1 → v ∈ stack
  kinds : ∀ v : Nat, v < R.nodes.size → s.state[v]! = 0 ∨ s.state[v]! = 1 ∨ s.state[v]! = 2
  stack : ∀ v ∈ stack, v < R.nodes.size ∧ s.state[v]! ≠ 0

theorem getElem!_lt {xs : Array Nat} {n : Nat} (h0 : 0 < n) (h : ∀ a ∈ xs, a < n) (i : Nat) : xs[i]! < n := by
  by_cases hi : i < xs.size
  · rw [getElem!_pos xs i hi]; exact h _ (Array.getElem_mem hi)
  · rw [getElem!_neg xs i hi]; exact h0

theorem look_ok {R : Resolved} {thru : Bool} (hR : R.Bounded) {s : FollowSt} {stack : List Nat} (h : s.Ok R thru stack) {v : Nat} (hv : v < R.nodes.size) :
    match s.look R thru v with
    | .ok ans => Followed R thru v ans
    | .error need => need < R.nodes.size ∧ s.state[need]! ≠ 2 := by
  have h0 : 0 < R.nodes.size := by omega
  unfold FollowSt.look
  cases hn : R.nodes[v]! with
  | param i => exact .param hn
  | named d args =>
    obtain ⟨hr, ha⟩ := hR.named v d args hv hn
    dsimp only
    by_cases h1 : s.state[R.defs[d]!.root]! = 2
    · rw [ite_eq_right (by simp [h1])]
      have f1 := h.done _ hr h1
      cases hp : s.out[R.defs[d]!.root]!.param with
      | none => exact .ends hn f1 hp
      | some i =>
        dsimp only
        have hai := getElem!_lt h0 ha i
        by_cases h2 : s.state[args[i]!]! = 2
        · rw [ite_eq_right (by simp [h2])]; exact .arg hn f1 hp (h.done _ hai h2)
        · rw [ite_eq_left (by simpa using h2)]; exact ⟨hai, h2⟩
    · rw [ite_eq_left (by simpa using h1)]; exact ⟨hr, h1⟩
  | wrap w a =>
    have ha := hR.wrap v _ a hv hn
    cases w with
    | secret =>
      cases thru with
      | false => exact .here (by simp [hn]) (by simp [hn]) (by simp)
      | true =>
        dsimp only
        rw [ite_eq_right (by simp)]
        by_cases h2 : s.state[a]! = 2
        · rw [ite_eq_right (by simp [h2])]; exact .secret rfl hn (h.done _ ha h2)
        · rw [ite_eq_left (by simpa using h2)]; exact ⟨ha, h2⟩
    | _ => exact .here (by simp [hn]) (by simp [hn]) (by simp [hn])
  | _ => exact .here (by simp [hn]) (by simp [hn]) (by simp [hn])

theorem state_set {xs : Array Nat} {v x : Nat} (hv : v < xs.size) (u : Nat) : (xs.set! v x)[u]! = if u = v then x else xs[u]! := by
  by_cases h : u = v
  · subst h; simp [hv]
  · rw [ite_eq_right h]
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
    rw [Array.getElem?_setIfInBounds_ne (Ne.symm h)]

theorem count_set {xs : Array Nat} {v x : Nat} (hv : v < xs.size) (h0 : xs[v]! = 0) (hx : x ≠ 0) : (xs.set! v x).count 0 + 1 = xs.count 0 := by
  have e : xs[v] = 0 := by rw [← h0]; simp [hv]
  rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds_def, dite_eq_left hv, Array.count_set]
  have : 0 < xs.count 0 := Array.count_pos_iff.mpr (e ▸ Array.getElem_mem hv)
  simp [e, hx]; omega

theorem count_set_ne {xs : Array Nat} {v x : Nat} (hv : v < xs.size) (h0 : xs[v]! ≠ 0) (hx : x ≠ 0) : (xs.set! v x).count 0 = xs.count 0 := by
  have e : xs[v] ≠ 0 := by have : xs[v]! = xs[v] := by simp [hv]
                           rw [← this]; exact h0
  rw [Array.set!_eq_setIfInBounds, Array.setIfInBounds_def, dite_eq_left hv, Array.count_set]
  simp [e, hx]

variable {σ : Type}

theorem bind_run {α β : Type} (x : M σ α) (f : α → M σ β) (t : LoadSt σ) : (x >>= f) t = match x t with
    | .ok a t' => f a t'
    | .error e t' => .error e t' := by
  simp only [Bind.bind, EStateM.bind]; cases x t <;> rfl

/-- The loop, from any of its rounds: it ends before its fuel, with an answer for each node on the stack, each round paid by a node looked at or answered. -/
theorem followLoop_ok {R : Resolved} {thru : Bool} (hR : R.Bounded) : ∀ (m : Nat) (stack : List Nat) (s : FollowSt) (t : LoadSt σ), s.Ok R thru stack →
    2 * s.new + stack.length ≤ m → match followLoop R thru m stack s t with
    | .ok s' t' => s'.Ok R thru [] ∧ (∀ v ∈ stack, s'.state[v]! = 2) ∧ (∀ v : Nat, v < R.nodes.size → s.state[v]! = 2 → s'.state[v]! = 2) ∧
        t'.work + 2 * s'.new ≤ t.work + 2 * s.new + stack.length ∧ t'.cost = t.cost ∧ t'.data = t.data
    | .error e t' => e.code ≠ .outOfFuel ∧ t'.work ≤ t.work + 2 * s.new + stack.length ∧ t'.cost = t.cost := by
  intro m
  induction m with
  | zero =>
    intro stack s t h hm
    cases stack with
    | nil => exact ⟨h, by simp, fun _ _ h => h, by simp, rfl, rfl⟩
    | cons v stack => simp at hm
  | succ m ih =>
    intro stack s t h hm
    cases stack with
    | nil => exact ⟨h, by simp, fun _ _ h => h, by simp, rfl, rfl⟩
    | cons v stack =>
      obtain ⟨hv, hop⟩ := h.stack v List.mem_cons_self
      have hv' : v < s.state.size := by rw [h.state]; exact hv
      have hl := look_ok hR h hv
      rw [List.length_cons] at hm ⊢
      -- After the step of this round.
      let t1 : LoadSt σ := { t with work := t.work + 1 }
      have hstep : followLoop R thru (m + 1) (v :: stack) s t = (match s.look R thru v with
          | .ok ans => followLoop R thru m stack { out := s.out.set! v ans, state := s.state.set! v 2 } t1
          | .error need =>
            (if s.state[need]! == 1 then
              errAt .unguardedRecursion s!"{msgText R.defs[R.owner[need]!]!.name} refers to itself without a record, array or variant in between" R.defs[R.owner[need]!]!
            else followLoop R thru m (need :: v :: stack) { out := s.out, state := s.state.set! need 1 } : M σ FollowSt) t1) := by
        rw [followLoop]
        show (match s.look R thru v with | .ok _ => _ | .error _ => _ : M σ FollowSt) t1 = _
        cases s.look R thru v <;> rfl
      rw [hstep]
      cases hk : s.look R thru v with
      | ok ans =>
        rw [hk] at hl
        dsimp only at hl ⊢
        have hans : ans = ans := rfl
        have hsz : (s.out.set! v ans).size = R.nodes.size := by simp [h.out]
        have hnew : ({ out := s.out.set! v ans, state := s.state.set! v 2 } : FollowSt).new = s.new := count_set_ne hv' hop (by decide)
        have hok : FollowSt.Ok R thru { out := s.out.set! v ans, state := s.state.set! v 2 } stack := by
          refine ⟨hsz, by simp [h.state], fun u hu hs => ?_, fun u hu hs => ?_, fun u hu => ?_, fun u hu => ⟨(h.stack u (List.mem_cons_of_mem _ hu)).1, ?_⟩⟩
          · by_cases huv : u = v
            · subst huv
              have : (s.out.set! u ans)[u]! = ans := by simp [h.out, hv]
              dsimp only; rw [this]; exact hl
            · dsimp only at hs ⊢
              rw [state_set hv', ite_eq_right huv] at hs
              have : (s.out.set! v ans)[u]! = s.out[u]! := by
                simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds]
                rw [Array.getElem?_setIfInBounds_ne (Ne.symm huv)]
              rw [this]; exact h.done u hu hs
          · dsimp only at hs
            rw [state_set hv'] at hs
            split at hs
            · cases hs
            · next huv => exact (List.mem_cons.mp (h.open_ u hu hs)).resolve_left huv
          · dsimp only; rw [state_set hv']; split
            · exact .inr (.inr rfl)
            · exact h.kinds u hu
          · dsimp only; rw [state_set hv']; split
            · decide
            · exact (h.stack u (List.mem_cons_of_mem _ hu)).2
        have := ih stack _ t1 hok (by rw [hnew]; omega)
        rw [hnew] at this
        split at this
        · next s' t' he =>
          rw [he]
          obtain ⟨a1, a2, a3, a4, a5, a6⟩ := this
          refine ⟨a1, fun u hu => ?_, fun u hu hs => a3 u hu ?_, ?_, a5, a6⟩
          · rcases List.mem_cons.mp hu with rfl | hu
            · exact a3 u hv (by dsimp only; rw [state_set hv', ite_eq_left rfl])
            · exact a2 u hu
          · dsimp only; rw [state_set hv']; split
            · rfl
            · exact hs
          · show t'.work + 2 * s'.new ≤ t.work + 2 * s.new + (stack.length + 1)
            have : t1.work = t.work + 1 := rfl
            omega
        · next e t' he =>
          rw [he]
          obtain ⟨a1, a2, a3⟩ := this
          have : t1.work = t.work + 1 := rfl
          exact ⟨a1, by omega, a3⟩
      | error need =>
        rw [hk] at hl
        dsimp only at hl ⊢
        obtain ⟨h1, h2⟩ := hl
        by_cases h3 : s.state[need]! = 1
        · rw [ite_eq_left (by simpa using h3)]
          exact ⟨by simp, by show t.work + 1 ≤ _; omega, rfl⟩
        · rw [ite_eq_right (by simpa using h3)]
          have h4 : s.state[need]! = 0 := ((h.kinds need h1).resolve_right (by rintro (h | h); exact h3 h; exact h2 h))
          have hn' : need < s.state.size := by rw [h.state]; exact h1
          have hnew : ({ out := s.out, state := s.state.set! need 1 } : FollowSt).new + 1 = s.new := count_set hn' h4 (by decide)
          have hok : FollowSt.Ok R thru { out := s.out, state := s.state.set! need 1 } (need :: v :: stack) := by
            refine ⟨h.out, by simp [h.state], fun u hu hs => ?_, fun u hu hs => ?_, fun u hu => ?_, fun u hu => ?_⟩
            · dsimp only at hs ⊢
              rw [state_set hn'] at hs
              split at hs
              · cases hs
              · exact h.done u hu hs
            · dsimp only at hs
              rw [state_set hn'] at hs
              split at hs
              · next huv => subst huv; exact List.mem_cons_self
              · exact List.mem_cons_of_mem _ (h.open_ u hu hs)
            · dsimp only; rw [state_set hn']; split
              · exact .inr (.inl rfl)
              · exact h.kinds u hu
            · dsimp only
              rcases List.mem_cons.mp hu with rfl | hu
              · exact ⟨h1, by rw [state_set hn', ite_eq_left rfl]; decide⟩
              · refine ⟨(h.stack u hu).1, ?_⟩
                rw [state_set hn']; split
                · decide
                · exact (h.stack u hu).2
          have := ih (need :: v :: stack) _ t1 hok (by rw [List.length_cons, List.length_cons]; omega)
          rw [List.length_cons, List.length_cons] at this
          split at this
          · next s' t' he =>
            rw [he]
            obtain ⟨a1, a2, a3, a4, a5, a6⟩ := this
            refine ⟨a1, fun u hu => a2 u (List.mem_cons_of_mem _ hu), fun u hu hs => a3 u hu ?_, ?_, a5, a6⟩
            · dsimp only; rw [state_set hn', ite_eq_right (by rintro rfl; exact h2 hs)]; exact hs
            · show t'.work + 2 * s'.new ≤ t.work + 2 * s.new + (stack.length + 1)
              have : t1.work = t.work + 1 := rfl
              omega
          · next e t' he =>
            rw [he]
            obtain ⟨a1, a2, a3⟩ := this
            have : t1.work = t.work + 1 := rfl
            exact ⟨a1, by omega, a3⟩

/-- `follow` from the nodes `vs`: each has its answer at the end. -/
theorem followAll_ok {R : Resolved} {thru : Bool} (hR : R.Bounded) : ∀ (vs : List Nat) (s : FollowSt) (t : LoadSt σ), s.Ok R thru [] →
    (∀ v ∈ vs, v < R.nodes.size) → match followAll R thru vs s t with
    | .ok s' t' => s'.Ok R thru [] ∧ (∀ v ∈ vs, s'.state[v]! = 2) ∧ (∀ v : Nat, v < R.nodes.size → s.state[v]! = 2 → s'.state[v]! = 2) ∧
        t'.work + 2 * s'.new ≤ t.work + 2 * s.new + vs.length ∧ t'.cost = t.cost ∧ t'.data = t.data
    | .error e t' => e.code ≠ .outOfFuel ∧ t'.work ≤ t.work + 2 * s.new + vs.length ∧ t'.cost = t.cost := by
  intro vs
  induction vs with
  | nil => intro s t h _; exact ⟨h, by simp, fun _ _ h => h, by simp, rfl, rfl⟩
  | cons v vs ih =>
    intro s t h hvs
    have hv := hvs v List.mem_cons_self
    have hv' : v < s.state.size := by rw [h.state]; exact hv
    let t1 : LoadSt σ := { t with work := t.work + 1 }
    have hstep : followAll R thru (v :: vs) s t = (if s.state[v]! != 0 then followAll R thru vs s else (do
        let s ← followLoop R thru (2 * R.nodes.size) [v] { out := s.out, state := s.state.set! v 1 }
        followAll R thru vs s) : M σ FollowSt) t1 := rfl
    rw [hstep, List.length_cons]
    by_cases h0 : s.state[v]! = 0
    · rw [ite_eq_right (by simp [h0])]
      have hnew : ({ out := s.out, state := s.state.set! v 1 } : FollowSt).new + 1 = s.new := count_set hv' h0 (by decide)
      have hok : FollowSt.Ok R thru { out := s.out, state := s.state.set! v 1 } [v] := by
        refine ⟨h.out, by simp [h.state], fun u hu hs => ?_, fun u hu hs => ?_, fun u hu => ?_, fun u hu => ?_⟩
        · dsimp only at hs ⊢
          rw [state_set hv'] at hs
          split at hs
          · cases hs
          · exact h.done u hu hs
        · dsimp only at hs
          rw [state_set hv'] at hs
          split at hs
          · next huv => subst huv; exact List.mem_cons_self
          · exact absurd (h.open_ u hu hs) (by simp)
        · dsimp only; rw [state_set hv']; split
          · exact .inr (.inl rfl)
          · exact h.kinds u hu
        · rw [List.mem_singleton] at hu; subst hu
          exact ⟨hv, by dsimp only; rw [state_set hv', ite_eq_left rfl]; decide⟩
      have hle : s.new ≤ R.nodes.size := by rw [← h.state]; exact Array.count_le_size
      have := followLoop_ok hR (2 * R.nodes.size) [v] _ t1 hok (by simp only [List.length_singleton]; omega)
      simp only [List.length_singleton] at this
      rw [bind_run]
      have w1 : t1.work = t.work + 1 := rfl
      cases he : followLoop R thru (2 * R.nodes.size) [v] { out := s.out, state := s.state.set! v 1 } t1 with
      | error e t2 =>
        rw [he] at this
        obtain ⟨a1, a2, a3⟩ := this
        exact ⟨a1, by omega, a3⟩
      | ok s2 t2 =>
        rw [he] at this
        obtain ⟨a1, a2, a3, a4, a5, a6⟩ := this
        have := ih s2 t2 a1 fun u hu => hvs u (List.mem_cons_of_mem _ hu)
        dsimp only
        cases hf : followAll R thru vs s2 t2 with
        | error e t3 =>
          rw [hf] at this
          obtain ⟨b1, b2, b3⟩ := this
          exact ⟨b1, by omega, b3.trans a5⟩
        | ok s3 t3 =>
          rw [hf] at this
          obtain ⟨b1, b2, b3, b4, b5, b6⟩ := this
          refine ⟨b1, fun u hu => ?_, fun u hu hs => b3 u hu (a3 u hu ?_), by omega, b5.trans a5, b6.trans a6⟩
          · rcases List.mem_cons.mp hu with rfl | hu
            · exact b3 u hv (a2 u List.mem_cons_self)
            · exact b2 u hu
          · rw [state_set hv', ite_eq_right (by rintro rfl; rw [h0] at hs; cases hs)]; exact hs
    · rw [ite_eq_left (by simpa using h0)]
      have h2 : s.state[v]! = 2 := ((h.kinds v hv).resolve_left h0).resolve_left fun h1 => by simpa using h.open_ v hv h1
      have := ih s t1 h fun u hu => hvs u (List.mem_cons_of_mem _ hu)
      have w1 : t1.work = t.work + 1 := rfl
      cases hf : followAll R thru vs s t1 with
      | error e t3 => rw [hf] at this; obtain ⟨b1, b2, b3⟩ := this; exact ⟨b1, by omega, b3⟩
      | ok s3 t3 =>
        rw [hf] at this
        obtain ⟨b1, b2, b3, b4, b5, b6⟩ := this
        refine ⟨b1, fun u hu => ?_, b3, by omega, b5, b6⟩
        rcases List.mem_cons.mp hu with rfl | hu
        · exact b3 u hv h2
        · exact b2 u hu

/--
**`follow` answers every node, and takes at most three steps for each**, also
when it finds a recursion that nothing guards; it doesn't end by its fuel.
-/
theorem follow_ok {R : Resolved} {thru : Bool} (hR : R.Bounded) (t : LoadSt σ) : match follow R thru t with
    | .ok out t' => out.size = R.nodes.size ∧ (∀ v : Nat, v < R.nodes.size → Followed R thru v out[v]!) ∧ t'.work ≤ t.work + 3 * R.nodes.size ∧ t'.cost = t.cost ∧ t'.data = t.data
    | .error e t' => e.code ≠ .outOfFuel ∧ t'.work ≤ t.work + 3 * R.nodes.size ∧ t'.cost = t.cost := by
  have get0 : ∀ v : Nat, (Array.replicate R.nodes.size 0)[v]! = 0 := by
    intro v
    simp only [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.getElem?_replicate]
    split <;> rfl
  have hok : FollowSt.Ok R thru { out := Array.replicate R.nodes.size default, state := Array.replicate R.nodes.size 0 } [] :=
    ⟨by simp, by simp, fun v _ h => (by rw [get0] at h; cases h), fun v _ h => (by rw [get0] at h; cases h), fun v _ => .inl (get0 v), by simp⟩
  have hnew : ({ out := Array.replicate R.nodes.size default, state := Array.replicate R.nodes.size 0 } : FollowSt).new = R.nodes.size := by
    simp [FollowSt.new]
  have := followAll_ok hR (List.range R.nodes.size) _ t hok fun v hv => List.mem_range.mp hv
  rw [hnew, List.length_range] at this
  unfold follow
  rw [bind_run]
  cases hf : followAll R thru (List.range R.nodes.size) { out := Array.replicate R.nodes.size default, state := Array.replicate R.nodes.size 0 } t with
  | error e t3 => rw [hf] at this; obtain ⟨b1, b2, b3⟩ := this; exact ⟨b1, by omega, b3⟩
  | ok s3 t3 =>
    rw [hf] at this
    obtain ⟨b1, b2, b3, b4, b5, b6⟩ := this
    exact ⟨b1.out, fun v hv => b1.done v hv (b2 v (List.mem_range.mpr hv)), by omega, b5, b6⟩

end Haus.Compiled
