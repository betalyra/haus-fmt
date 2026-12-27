import Haus.Compiled.Proofs.Kinded

/-!
# What a binder binds (rules.md §4.2)

`bindersOf_ok`: the names that `bindersOf` gives are those the binder writes,
in order, each with its place in the value and with the types its nested
binders lead through (`NameAt`). `fill_takes`: `fill` puts the argument at
that place where the clause expects the name (`typedAt`), and nothing else.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang Haus.Schema

/-! ## Loops -/

theorem forIn_state {σ α β : Type} {f : α → β → M σ (ForInStep β)} (Inv : List α → β → LoadSt σ → Prop)
    (hf : ∀ pre a b s r s', Inv pre b s → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b' s') :
    ∀ (l pre : List α) (b b' : β) (s s' : LoadSt σ), Inv pre b s → (forIn l b f : M σ β) s = .ok b' s' → Inv (pre ++ l) b' s'
  | [], pre, b, b', s, s', h, hr => by
    rw [List.forIn_nil] at hr
    obtain ⟨rfl, rfl⟩ := pure_ok hr
    simpa using h
  | a :: l, pre, b, b', s, s', h, hr => by
    rw [List.forIn_cons] at hr
    obtain ⟨r, t, h1, hr⟩ := bind_ok hr
    obtain ⟨c, rfl, h2⟩ := hf pre a b s r t h h1
    have := forIn_state Inv hf l (pre ++ [a]) c b' t s' h2 hr
    simpa using this

/-- `forIn_state` from the start, for the elements of the list. -/
theorem forIn_mem {σ α β : Type} {f : α → β → M σ (ForInStep β)} {l : List α} (Inv : List α → β → LoadSt σ → Prop)
    (hf : ∀ pre a, a ∈ l → ∀ b s r s', Inv pre b s → f a b s = .ok r s' → ∃ b', r = .yield b' ∧ Inv (pre ++ [a]) b' s')
    {b b' : β} {s s' : LoadSt σ} (h : Inv [] b s) (hr : (forIn l b f : M σ β) s = .ok b' s') : Inv l b' s' := by
  have key : ∀ (l' pre : List α) (b : β) (s : LoadSt σ), (∀ a ∈ l', a ∈ l) → Inv pre b s → (forIn l' b f : M σ β) s = .ok b' s' → Inv (pre ++ l') b' s' := by
    intro l'
    induction l' with
    | nil => intro pre b s _ h hr; rw [List.forIn_nil] at hr; obtain ⟨rfl, rfl⟩ := pure_ok hr; simpa using h
    | cons a l' ih =>
      intro pre b s hm h hr
      rw [List.forIn_cons] at hr
      obtain ⟨r, t, h1, hr⟩ := bind_ok hr
      obtain ⟨c, rfl, h2⟩ := hf pre a (hm a List.mem_cons_self) b s r t h h1
      have := ih (pre ++ [a]) c t (fun x hx => hm x (List.mem_cons_of_mem _ hx)) h2 hr
      simpa using this
  simpa using key l [] b s (fun _ h => h) h hr

/-! ## Where names stand -/

mutual
/-- The places of the names of a binder in the value, in order. -/
def Binder.paths : Binder → List (List Nat)
  | .mk _ subs => subsPaths subs 0
def subsPaths : List Sub → Nat → List (List Nat)
  | [], _ => []
  | .skip :: ss, i => subsPaths ss (i + 1)
  | .name _ :: ss, i => [i] :: subsPaths ss (i + 1)
  | .bind b :: ss, i => b.paths.map (i :: ·) ++ subsPaths ss (i + 1)
end

mutual
/-- The names of a binder, in order. -/
def Binder.names : Binder → List String
  | .mk _ subs => subsNames subs
def subsNames : List Sub → List String
  | [] => []
  | .skip :: ss => subsNames ss
  | .name x :: ss => x :: subsNames ss
  | .bind b :: ss => b.names ++ subsNames ss
end

theorem subsNames_append : ∀ (ss ss' : List Sub), subsNames (ss ++ ss') = subsNames ss ++ subsNames ss' := by
  intro ss
  induction ss with
  | nil => intro ss'; simp [subsNames]
  | cons s ss ih => intro ss'; rw [List.cons_append]; cases s <;> simp only [subsNames, ih, List.cons_append, List.append_assoc]

theorem subsPaths_append : ∀ (ss ss' : List Sub) (i : Nat), subsPaths (ss ++ ss') i = subsPaths ss i ++ subsPaths ss' (i + ss.length) := by
  intro ss
  induction ss with
  | nil => intro ss' i; simp [subsPaths]
  | cons s ss ih =>
    intro ss' i
    have e : i + (s :: ss).length = i + 1 + ss.length := by simp; omega
    rw [List.cons_append, e]
    cases s <;> simp only [subsPaths, ih, List.cons_append, List.append_assoc]

/--
A name in a binder at the type of the node `n`: at the end of `path`, through
the types whose nested binders lead there, `none` for `std/uuid`'s `Uuid`.
What it is, is said by the type of the argument there (`boundOf`).
-/
inductive NameAt (T : Types) : Nat → List Nat → List (Option Nat) → Kind × Option Iv × Bool → Prop
  | here {n : Nat} {x : Kind × Option Iv × Bool} : boundOf T.nodes[n]! = some x → NameAt T n [] [] x
  | uuid {n : Nat} : T.nodes[n]! = .prim .uuid → NameAt T n [0] [none] (.text, none, true)
  | into {n e i : Nat} {closed : Bool} {ms : Array Member} {cases : Array CCase} {index : Std.HashMap Nat Nat} {path : List Nat}
      {through : List (Option Nat)} {x : Kind × Option Iv × Bool} :
      T.nodes[n]! = .named e #[] → T.nodes[T.defs[e]!.root]! = .variant closed ms → T.shapes[T.defs[e]!.root]! = .variant true cases index → cases.size = 1 →
      i < cases[0]!.args.size → NameAt T cases[0]!.args[i]! path through x → NameAt T n (i :: path) (some e :: through) x

/-- What has its characters read, and what has not, by its kind. -/
theorem NameAt.reads {T : Types} {n : Nat} {path : List Nat} {through : List (Option Nat)} {x : Kind × Option Iv × Bool} (h : NameAt T n path through x) :
    x.1 = .int ∨ x.1 = .bool → x.2.2 = false := by
  induction h with
  | @here n x h =>
    intro hk
    unfold boundOf at h
    generalize T.nodes[n]! = nd at h
    split at h <;> cases h <;> simp at hk <;> rfl
  | uuid _ => intro hk; simp at hk
  | into _ _ _ _ _ _ ih => exact ih

/-- A name that a binder on arguments of the types `args` binds, the binder being at `path`, `through`. -/
def BoundAt (T : Types) (args : Array Nat) (path : List Nat) (through : List (Option Nat)) (b : Bound) : Prop :=
  ∃ i p th, b.path = path ++ i :: p ∧ b.through = through ++ th ∧ i < args.size ∧ NameAt T args[i]! p th (b.kind, b.iv, b.reads)

/-- **The names of a binder**, in order, each with its place and the types on the way. -/
theorem bindersOf_ok {T : Types} {unit off : Nat} : ∀ (n : Nat) {b : Binder} {args : Array Nat} {path : List Nat} {through : List (Option Nat)}
    {acc acc' : Array Bound} {t t' : LoadSt FileSt}, bindersOf T unit off n b args path through acc t = .ok acc' t' →
    ∃ new : List Bound, acc'.toList = acc.toList ++ new ∧ (∀ x ∈ new, BoundAt T args path through x) ∧ new.map (·.path) = b.paths.map (path ++ ·) ∧
      new.map (·.name) = b.names := by
  intro n
  induction n with
  | zero => intro b args path through acc acc' t t' h; unfold bindersOf at h; cases h
  | succ n ih =>
    intro b args path through acc acc' t t' h
    obtain ⟨tag, subs⟩ := b
    unfold bindersOf at h
    dsimp only at h
    by_cases hsz : subs.length = args.size
    case neg =>
      rw [ite_eq_left (by simpa using hsz)] at h
      exact (badRule_bind h).elim
    rw [ite_eq_right (by simpa using hsz)] at h
    obtain ⟨st, t1, h1, h2⟩ := bind_ok h
    obtain ⟨rfl, _⟩ := pure_ok h2
    have key := forIn_state (Inv := fun pre (st : Array Bound × Nat) (_ : LoadSt FileSt) => pre.length ≤ args.size → st.2 = pre.length ∧ ∃ new : List Bound,
      st.1.toList = acc.toList ++ new ∧ (∀ x ∈ new, BoundAt T args path through x) ∧ new.map (·.path) = (subsPaths pre 0).map (path ++ ·) ∧
      new.map (·.name) = subsNames pre) ?_ subs [] _ _ _ _
      (fun _ => ⟨rfl, [], by simp, by simp, by simp [subsPaths], by simp [subsNames]⟩) h1
    · obtain ⟨_, new, g1, g2, g3, g4⟩ := key (by simp [hsz])
      exact ⟨new, g1, g2, by simpa [Binder.paths] using g3, by simpa [Binder.names] using g4⟩
    · intro pre s st0 u r u' hi hr
      obtain ⟨_, u1, _, k2⟩ := bind_ok hr
      -- What a sub-binder adds.
      have add : ∀ {more : List Bound} {a : Array Bound}, a.toList = st0.1.toList ++ more →
          (pre.length < args.size → st0.2 = pre.length → (∀ x ∈ more, BoundAt T args path through x) ∧ more.map (·.path) = (subsPaths [s] pre.length).map (path ++ ·) ∧
            more.map (·.name) = subsNames [s]) →
          ((pre ++ [s]).length ≤ args.size → st0.2 + 1 = (pre ++ [s]).length ∧ ∃ new : List Bound,
            a.toList = acc.toList ++ new ∧ (∀ x ∈ new, BoundAt T args path through x) ∧ new.map (·.path) = (subsPaths (pre ++ [s]) 0).map (path ++ ·) ∧
              new.map (·.name) = subsNames (pre ++ [s])) := by
        intro more a ha hm hl
        rw [List.length_append, List.length_singleton] at hl
        obtain ⟨g0, new, g1, g2, g3, g4⟩ := hi (by omega)
        obtain ⟨m1, m2, m3⟩ := hm (by omega) g0
        refine ⟨by rw [g0]; simp, new ++ more, by rw [ha, g1, List.append_assoc], fun x hx => ?_, ?_, by rw [List.map_append, g4, m3, subsNames_append]⟩
        · rcases List.mem_append.mp hx with hx | hx
          · exact g2 x hx
          · exact m1 x hx
        · rw [List.map_append, g3, m2, subsPaths_append, List.map_append, Nat.zero_add]
      cases s with
      | skip => obtain ⟨rfl, _⟩ := pure_ok k2; exact ⟨_, rfl, add (more := []) (by simp) fun _ _ => ⟨by simp, by simp [subsPaths], by simp [subsNames]⟩⟩
      | name x =>
        dsimp only at k2
        cases hb : boundOf T.nodes[args[st0.2]!]! with
        | none => rw [hb] at k2; exact (badRule_bind k2).elim
        | some y =>
          rw [hb] at k2
          obtain ⟨rfl, _⟩ := pure_ok k2
          refine ⟨_, rfl, add (more := [{ name := x, path := path ++ [st0.2], through, kind := y.1, iv := y.2.1, reads := y.2.2 }]) (by simp) fun hl e => ⟨fun z hz => ?_, by simp [subsPaths, e], by simp [subsNames]⟩⟩
          rw [List.mem_singleton] at hz; subst hz
          exact ⟨st0.2, [], [], rfl, by simp, by omega, .here hb⟩
      | bind b =>
        dsimp only at k2
        generalize hnd : T.nodes[args[st0.2]!]! = nd at k2
        cases nd with
        | prim p =>
          cases p with
          | uuid =>
            dsimp only at k2
            obtain ⟨btag, bsubs⟩ := b
            simp only [Binder.tag, Binder.subs] at k2
            generalize he : (btag, bsubs) = bt at k2
            split at k2
            · next s' =>
              simp only [Prod.mk.injEq] at he
              obtain ⟨_, rfl⟩ := he
              split at k2
              · next x =>
                obtain ⟨rfl, _⟩ := pure_ok k2
                refine ⟨_, rfl, add (more := [{ name := x, path := path ++ [st0.2, 0], through := through ++ [none], kind := .text, reads := true }]) (by simp)
                  fun hl e => ⟨fun z hz => ?_, by simp [subsPaths, Binder.paths, e], by simp [subsNames, Binder.names]⟩⟩
                rw [List.mem_singleton] at hz; subst hz
                exact ⟨st0.2, [0], [none], rfl, rfl, by omega, .uuid hnd⟩
              · obtain ⟨rfl, _⟩ := pure_ok k2; exact ⟨_, rfl, add (more := []) (by simp) fun _ _ => ⟨by simp, by simp [subsPaths, Binder.paths], by simp [subsNames, Binder.names]⟩⟩
              · exact (badRule_bind k2).elim
            · exact (badRule_bind k2).elim
          | _ => exact (badRule_bind k2).elim
        | named e' as =>
          dsimp only at k2
          by_cases ha : (!as.isEmpty) = true
          · rw [ite_eq_left ha] at k2; exact (badRule_bind k2).elim
          · rw [ite_eq_right ha] at k2
            have has : as = #[] := by simpa using ha
            subst has
            generalize hnr : T.nodes[T.defs[e']!.root]! = nr at k2
            generalize hsh : T.shapes[T.defs[e']!.root]! = sh at k2
            generalize he : (nr, sh) = ns at k2
            split at k2
            · next closed ms cases index =>
              simp only [Prod.mk.injEq] at he
              obtain ⟨rfl, rfl⟩ := he
              by_cases hc : (!T.defs[e']!.direct || cases.size != 1 || cases[0]!.tag != b.tag) = true
              · rw [ite_eq_left hc] at k2; exact (badRule_bind k2).elim
              · rw [ite_eq_right hc] at k2
                simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not] at hc
                obtain ⟨a, u2, k4, k5⟩ := bind_ok k2
                obtain ⟨rfl, _⟩ := pure_ok k5
                obtain ⟨more, g1, g2, g3, g4⟩ := ih k4
                refine ⟨_, rfl, add g1 fun hl e => ⟨fun z hz => ?_, ?_, by rw [g4]; simp [subsNames]⟩⟩
                · obtain ⟨i, p, th, h1, h2, h3, h4⟩ := g2 z hz
                  exact ⟨st0.2, i :: p, some e' :: th, by rw [h1]; simp, by rw [h2]; simp, by omega, .into hnd hnr hsh hc.1.2 h3 h4⟩
                · rw [g3, e]; simp [subsPaths, List.map_map, Function.comp_def]
            · exact (badRule_bind k2).elim
        | _ => exact (badRule_bind k2).elim

/-! ## The arguments in their places -/

/-- The part of a value at a path of a binder; the string of a `Uuid` is its one argument. -/
def typedAt : Typed → List Nat → Typed
  | x, [] => x
  | x, i :: p => typedAt ((match x with
      | .case _ ys => ys.toArray
      | .uuid s => #[.str s]
      | _ => #[] : Array Typed).getD i default) p

/-- `fill`, by the places of the names: the `k`-th name on, as `take` says. -/
def putNames (take : Nat → Option Take) (get : List Nat → Typed) : List (List Nat) → Nat → Array V → Array V
  | [], _, vs => vs
  | p :: ps, k, vs => putNames take get ps (k + 1) (match take k with
      | some (.name dst reads) => vs.set! dst (ofTyped reads (get p))
      | _ => vs)

theorem putNames_append {take : Nat → Option Take} {get : List Nat → Typed} : ∀ (ps qs : List (List Nat)) (k : Nat) (vs : Array V),
    putNames take get (ps ++ qs) k vs = putNames take get qs (k + ps.length) (putNames take get ps k vs) := by
  intro ps
  induction ps with
  | nil => intro qs k vs; rfl
  | cons p ps ih => intro qs k vs; rw [List.cons_append]; simp only [putNames, ih, List.length_cons]; congr 1; omega

theorem putNames_map {take : Nat → Option Take} {get : List Nat → Typed} (f : List Nat → List Nat) : ∀ (ps : List (List Nat)) (k : Nat) (vs : Array V),
    putNames take get (ps.map f) k vs = putNames take (fun p => get (f p)) ps k vs := by
  intro ps
  induction ps with
  | nil => intro k vs; rfl
  | cons p ps ih => intro k vs; simp only [List.map_cons, putNames, ih]

theorem putNames_congr {take : Nat → Option Take} {get get' : List Nat → Typed} : ∀ (ps : List (List Nat)) (k : Nat) (vs : Array V),
    (∀ p ∈ ps, get p = get' p) → putNames take get ps k vs = putNames take get' ps k vs := by
  intro ps
  induction ps with
  | nil => intro k vs _; rfl
  | cons p ps ih =>
    intro k vs h
    simp only [putNames, h p List.mem_cons_self]
    exact ih _ _ fun q hq => h q (List.mem_cons_of_mem _ hq)

theorem subsPaths_cons : ∀ {ss : List Sub} {i : Nat} {p : List Nat}, p ∈ subsPaths ss i → ∃ j q, p = j :: q := by
  intro ss
  induction ss with
  | nil => intro i p h; simp [subsPaths] at h
  | cons s ss ih =>
    intro i p h
    cases s with
    | skip => exact ih h
    | name x =>
      simp only [subsPaths, List.mem_cons] at h
      rcases h with rfl | h
      · exact ⟨i, [], rfl⟩
      · exact ih h
    | bind b =>
      simp only [subsPaths, List.mem_append, List.mem_map] at h
      rcases h with ⟨q, _, rfl⟩ | h
      · exact ⟨i, q, rfl⟩
      · exact ih h

theorem Binder.paths_cons {b : Binder} {p : List Nat} (h : p ∈ b.paths) : ∃ j q, p = j :: q := by
  obtain ⟨tag, subs⟩ := b
  exact subsPaths_cons (by simpa only [Binder.paths] using h)

/-- The part of a list of arguments at a path. -/
def argAt (xs : Array Typed) : List Nat → Typed
  | [] => default
  | i :: p => typedAt (xs.getD i default) p

mutual
theorem fill_takes {take : Nat → Option Take} (ht : ∀ k t, take k = some t → ∃ dst reads, t = .name dst reads) : ∀ (b : Binder) (k : Nat) (xs : Array Typed) (vs : Array V),
    fill (b.takes take k).1 xs vs = putNames take (argAt xs) b.paths k vs ∧ (b.takes take k).2 = k + b.paths.length
  | .mk _ subs, k, xs, vs => by simpa only [Binder.takes, Binder.paths] using fill_subs ht subs 0 k xs vs
theorem fill_subs {take : Nat → Option Take} (ht : ∀ k t, take k = some t → ∃ dst reads, t = .name dst reads) : ∀ (ss : List Sub) (i k : Nat) (xs : Array Typed) (vs : Array V),
    fill (subsTakes take ss i k).1 xs vs = putNames take (argAt xs) (subsPaths ss i) k vs ∧ (subsTakes take ss i k).2 = k + (subsPaths ss i).length
  | [], i, k, xs, vs => ⟨by simp only [subsTakes, subsPaths, putNames, fill], rfl⟩
  | .skip :: ss, i, k, xs, vs => by simpa only [subsTakes, subsPaths] using fill_subs ht ss (i + 1) k xs vs
  | .name _ :: ss, i, k, xs, vs => by
    have ih := fun vs => fill_subs ht ss (i + 1) (k + 1) xs vs
    simp only [subsTakes, subsPaths, putNames, List.length_cons]
    refine ⟨?_, by rw [(ih vs).2]; omega⟩
    cases h : take k with
    | none => exact (ih vs).1
    | some t =>
      obtain ⟨dst, reads, rfl⟩ := ht k t h
      simp only [fill]
      exact (ih _).1
  | .bind b :: ss, i, k, xs, vs => by
    have h1 := fun xs vs => fill_takes ht b k xs vs
    have ih := fun vs => fill_subs ht ss (i + 1) (b.takes take k).2 xs vs
    simp only [subsTakes, subsPaths, List.length_append, List.length_map, fill]
    refine ⟨?_, by rw [(ih vs).2, (h1 xs vs).2]; omega⟩
    rw [(ih _).1, (h1 _ _).1, (h1 xs vs).2, putNames_append, putNames_map, List.length_map]
    congr 1
    refine putNames_congr _ _ _ fun p hp => ?_
    obtain ⟨j, q, rfl⟩ := Binder.paths_cons hp
    rfl
end

mutual
/-- What a binder takes nests as many binders as are written in it: reaching each is an operation that loading counted (rules.md §7.4). -/
theorem takes_nests {take : Nat → Option Take} (ht : ∀ k t, take k = some t → ∃ dst reads, t = .name dst reads) : ∀ (b : Binder) (k : Nat),
    (b.takes take k).1.nests = b.nested
  | .mk _ subs, k => by simpa only [Binder.takes, Binder.nested] using subs_nests ht subs 0 k
theorem subs_nests {take : Nat → Option Take} (ht : ∀ k t, take k = some t → ∃ dst reads, t = .name dst reads) : ∀ (ss : List Sub) (i k : Nat),
    (subsTakes take ss i k).1.nests = subsNested ss
  | [], i, k => by simp only [subsTakes, subsNested, Takes.nests]
  | .skip :: ss, i, k => by simpa only [subsTakes, subsNested] using subs_nests ht ss (i + 1) k
  | .name _ :: ss, i, k => by
    have ih := subs_nests ht ss (i + 1) (k + 1)
    simp only [subsTakes, subsNested]
    cases h : take k with
    | none => exact ih
    | some t =>
      obtain ⟨dst, reads, rfl⟩ := ht k t h
      simp only [Takes.nests, Take.nests, ih, Nat.zero_add]
  | .bind b :: ss, i, k => by
    simp only [subsTakes, subsNested, Takes.nests, Take.nests, takes_nests ht b k, subs_nests ht ss (i + 1) _]
end

/-- Where the names went: each in its own place, and the other places as they were. -/
theorem putNames_ok {take : Nat → Option Take} {get : List Nat → Typed} : ∀ (ps : List (List Nat)) (k : Nat) (vs : Array V),
    (∀ i j dst r r', k ≤ i → i < k + ps.length → k ≤ j → j < k + ps.length → take i = some (.name dst r) → take j = some (.name dst r') → i = j) →
    (putNames take get ps k vs).size = vs.size ∧
    (∀ j p dst r, ps[j]? = some p → take (k + j) = some (.name dst r) → dst < vs.size → (putNames take get ps k vs)[dst]! = ofTyped r (get p)) ∧
    ∀ d, (∀ j r, j < ps.length → take (k + j) ≠ some (.name d r)) → (putNames take get ps k vs)[d]! = vs[d]! := by
  intro ps
  induction ps with
  | nil => intro k vs _; exact ⟨rfl, fun j p dst r h => by simp at h, fun _ _ => rfl⟩
  | cons p ps ih =>
    intro k vs hinj
    rw [List.length_cons] at hinj
    obtain ⟨vs1, hvs1⟩ : ∃ vs1, vs1 = (match take k with | some (.name dst reads) => vs.set! dst (ofTyped reads (get p)) | _ => vs) := ⟨_, rfl⟩
    have hsz : vs1.size = vs.size := by rw [hvs1]; split <;> simp
    obtain ⟨h1, h2, h3⟩ := ih (k + 1) vs1 (fun i j dst r r' a b c d => hinj i j dst r r' (by omega) (by omega) (by omega) (by omega))
    simp only [putNames]
    rw [← hvs1]
    refine ⟨h1.trans hsz, fun j q dst r hj ht hd => ?_, fun d hd => ?_⟩
    · cases j with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at hj; subst hj
        rw [Nat.add_zero] at ht
        rw [h3 dst fun j r' hj ht' => by have := hinj k (k + 1 + j) dst r r' (by omega) (by omega) (by omega) (by omega) ht ht'; omega, hvs1, ht]
        simp [hd]
      | succ j =>
        rw [List.getElem?_cons_succ] at hj
        exact h2 j q dst r hj (by rw [show k + 1 + j = k + (j + 1) by omega]; exact ht) (by omega)
    · rw [h3 d fun j r hj => by rw [show k + 1 + j = k + (j + 1) by omega]; exact hd (j + 1) r (by simpa using hj), hvs1]
      split
      · next dst r ht =>
        have : dst ≠ d := by rintro rfl; exact hd 0 r (by simp) (by simpa using ht)
        simp [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, Array.set!_eq_setIfInBounds, this]
      · rfl

end Haus.Compiled
