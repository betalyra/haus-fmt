import Haus.Compiled.Proofs.Written

/-!
# What the definitions of a file mean (rules.md §5.3, §6.4)

`loadFn` and `loadPat` keep what the tables of a file mean: every function
is its body with the arguments for the parameters (`callsOf`), and every
check of a named pattern is a range or that pattern's conditions as they are
written (`PatsOk`). `patsMean_of`: so are the checks of any pattern built
from them.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String}

/-- Every check of a named pattern of the file has a meaning. -/
def PatsOk (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (pats : Array PDef) : Prop :=
  ∀ (q : Nat) P, pats[q]? = some P → ∀ ch ∈ P.checks, ∃ m, CheckIs D call str ch m

theorem CheckIs.shift {ch : PCheck} {m : MCheck} (h : CheckIs D call str ch m) (n : Nat) : ∃ m', CheckIs D call str (ch.shift n) m' := by
  cases h with
  | range => exact ⟨_, .range⟩
  | @conds t caps cs mcaps xs may e1 e2 e3 =>
    let mc : List MCap := mcaps.map fun c => (c.1 + n, c.2.1, c.2.2)
    have hnm : mc.map (·.2.2) = mcaps.map (·.2.2) := by simp only [mc, List.map_map]; rfl
    have hk : capKind mc = capKind mcaps := by
      funext x
      have : ∀ l : List MCap, capOf (l.map fun c => (c.1 + n, c.2.1, c.2.2)) x = (capOf l x).map fun c => (c.1 + n, c.2.1, c.2.2) := by
        intro l
        induction l with
        | nil => rfl
        | cons c l ih =>
          simp only [capOf, List.map_cons, List.find?_cons] at ih ⊢
          cases c.2.2 == x with
          | true => rfl
          | false => exact ih
      unfold capKind
      simp only [mc, this]
      cases capOf mcaps x with
      | none => rfl
      | some c => obtain ⟨a, b, c⟩ := c; cases b <;> rfl
    refine ⟨.conds (t + n) mc xs, .conds (may := may) ?_ (by rw [hnm]; exact e2) (by rw [hnm, hk]; exact e3)⟩
    rw [Array.toList_map, ← e1]
    simp only [mc, List.map_map]; rfl

theorem alike_of_all {α β : Type} {R : α → β → Prop} : ∀ {l : List α}, (∀ a ∈ l, ∃ b, R a b) → ∃ bs, Alike R l bs
  | [], _ => ⟨[], .nil⟩
  | a :: l, h => by
    obtain ⟨b, hb⟩ := h a List.mem_cons_self
    obtain ⟨bs, hbs⟩ := alike_of_all fun a ha => h a (List.mem_cons_of_mem _ ha)
    exact ⟨b :: bs, .cons hb hbs⟩

/-- The checks of a pattern that is built are ranges, and those of the named patterns in it; its captures are those written. -/
theorem buildPat_checks {env : Env} (hpo : PatsOk D call str env.pats) {p : Pat} {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built}
    {t t' : LoadSt FileSt} (hb : buildPat env p ranges first t = .ok B t') :
    (∀ ch ∈ B.checks, ∃ m, CheckIs D call str ch m) ∧ B.caps.size = (p.toList.filter fun n => n matches .cap _ _ _).length := by
  unfold buildPat at hb
  have key : ∀ (ns : List PNode) (cores : Array Core) (next : Nat) (checks : Array PCheck) (caps : Array Nat) (t : LoadSt FileSt),
      (∀ ch ∈ checks, ∃ m, CheckIs D call str ch m) → buildPat.go env ranges ns cores next checks caps t = .ok B t' →
      (∀ ch ∈ B.checks, ∃ m, CheckIs D call str ch m) ∧ B.caps.size = caps.size + (ns.filter fun n => n matches .cap _ _ _).length := by
    intro ns
    induction ns with
    | nil => intro cores next checks caps t hc h; unfold buildPat.go at h; obtain ⟨rfl, _⟩ := pure_ok h; exact ⟨hc, by simp⟩
    | cons n ns ih =>
      intro cores next checks caps t hc h
      unfold buildPat.go at h
      obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      obtain ⟨⟨a, b, c⟩, t2, h3, h4⟩ := bind_ok h2
      have step : (∀ ch ∈ b, ∃ m, CheckIs D call str ch m) ∧ c.size = caps.size + ([n].filter fun n => n matches .cap _ _ _).length := by
        cases n with
        | lit s => obtain ⟨_, t3, h5, h6⟩ := bind_ok h3; obtain ⟨h7, _⟩ := pure_ok h6; cases h7; exact ⟨hc, by simp⟩
        | name n =>
          unfold buildNode at h3
          dsimp only at h3
          cases hf : env.find? n with
          | none => rw [hf] at h3; obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact ⟨hc, by simp⟩
          | some x =>
            rw [hf] at h3
            cases x with
            | chars _ _ _ => obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact ⟨hc, by simp⟩
            | pat q =>
              obtain ⟨_, t3, h5, h6⟩ := bind_ok h3
              obtain ⟨h7, _⟩ := pure_ok h6
              cases h7
              refine ⟨fun ch hch => ?_, by simp⟩
              rcases Array.mem_append.mp hch with hch | hch
              · exact hc ch hch
              · obtain ⟨ch', hch', rfl⟩ := Array.mem_map.mp hch
                have hq : ∃ P, env.pats[q]? = some P ∧ ch' ∈ P.checks := by
                  cases hp : env.pats[q]? with
                  | none =>
                    rw [Array.getElem!_eq_getD, Array.getD_eq_getD_getElem?, hp] at hch'
                    exact (Array.not_mem_empty ch' hch').elim
                  | some P => rw [getElem!_of_getElem? hp] at hch'; exact ⟨P, rfl, hch'⟩
                obtain ⟨P, hP, hm⟩ := hq
                obtain ⟨m, hm⟩ := hpo q P hP ch' hm
                exact hm.shift _
        | cap x a r =>
          obtain ⟨h7, _⟩ := pure_ok h3
          simp only [Prod.mk.injEq] at h7
          obtain ⟨_, rfl, rfl⟩ := h7
          refine ⟨fun ch hch => ?_, by simp⟩
          split at hch
          · rcases Array.mem_push.mp hch with hch | rfl
            · exact hc ch hch
            · exact ⟨_, .range⟩
          · exact hc ch hch
        | _ => obtain ⟨h7, _⟩ := pure_ok h3; cases h7; exact ⟨hc, by simp⟩
      obtain ⟨g1, g2⟩ := ih _ _ _ _ _ step.1 h4
      refine ⟨g1, ?_⟩
      rw [g2, step.2, show n :: ns = [n] ++ ns from rfl, List.filter_append, List.length_append]; omega
  obtain ⟨g1, g2⟩ := key p.toList _ first #[] #[] t (by simp) hb
  exact ⟨g1, by simpa using g2⟩

theorem patsMean_of {env : Env} (h : PatsOk D call str env.pats) : PatsMean D call str env := by
  intro p ranges first B t t' hb
  exact alike_of_all fun ch hch => (buildPat_checks h hb).1 ch (Array.mem_toList_iff.mp hch)

/-- One capture for each capture written. -/
theorem scopePat_count {env : Env} {p : Pat} {bound taken : Std.HashSet String} {off : Nat} {facts : Array PFacts} {caps : Array Cap} {t t' : LoadSt FileSt}
    (h : scopePat env p bound off t = .ok (facts, caps, taken) t') : caps.size = (p.toList.filter fun n => n matches .cap _ _ _).length := by
  unfold scopePat at h
  obtain ⟨⟨rep, opt⟩, t1, _, h2⟩ := bind_ok h
  have key : ∀ (ns : List PNode) (i : Nat) (facts0 : Array PFacts) (caps0 : Array Cap) (bound0 : Std.HashSet String) (t : LoadSt FileSt),
      scopePat.go env off rep opt ns i facts0 caps0 bound0 t = .ok (facts, caps, taken) t' → caps.size = caps0.size + (ns.filter fun n => n matches .cap _ _ _).length := by
    intro ns
    induction ns with
    | nil => intro i facts0 caps0 bound0 t h; unfold scopePat.go at h; obtain ⟨h1, _⟩ := pure_ok h; cases h1; simp
    | cons n ns ih =>
      intro i facts0 caps0 bound0 t h
      unfold scopePat.go at h
      obtain ⟨_, t2, h1, h2⟩ := bind_ok h
      obtain ⟨⟨caps1, bound1⟩, t3, h3, h4⟩ := bind_ok h2
      have step : caps1.size = caps0.size + ([n].filter fun n => n matches .cap _ _ _).length := by
        unfold scopeNode at h3
        dsimp only at h3
        cases n with
        | lit s => obtain ⟨_, _, _, h⟩ := bind_ok h3; obtain ⟨h, _⟩ := pure_ok h; cases h; simp
        | range _ _ | count _ _ _ => obtain ⟨_, _, _, h⟩ := bind_ok h3; obtain ⟨h, _⟩ := pure_ok h; cases h; simp
        | group _ | opt _ | star _ | seq _ | alt _ => obtain ⟨h, _⟩ := pure_ok h3; cases h; simp
        | name n =>
          dsimp only at h3
          cases hq : env.find? n with
          | none => rw [hq] at h3; cases h3
          | some x =>
            rw [hq] at h3
            cases x with
            | chars _ _ _ => obtain ⟨h, _⟩ := pure_ok h3; cases h; simp
            | pat q => obtain ⟨_, _, _, h⟩ := bind_ok h3; obtain ⟨h, _⟩ := pure_ok h; cases h; simp
        | cap x a r =>
          obtain ⟨_, _, _, h⟩ := bind_ok h3
          obtain ⟨_, _, _, h⟩ := bind_ok h
          cases r with
          | none => obtain ⟨_, _, _, h⟩ := bind_ok h; obtain ⟨h, _⟩ := pure_ok h; cases h; simp
          | some lh =>
            obtain ⟨lo, hi⟩ := lh
            dsimp only at h
            obtain ⟨_, _, _, h⟩ := bind_ok h
            obtain ⟨_, _, _, h⟩ := bind_ok h
            obtain ⟨_, _, _, h⟩ := bind_ok h
            obtain ⟨_, _, _, h⟩ := bind_ok h
            obtain ⟨h, _⟩ := pure_ok h; cases h; simp
      rw [ih _ _ _ _ _ h4, step, show n :: ns = [n] ++ ns from rfl, List.filter_append, List.length_append]; omega
  simpa using key p.toList 0 _ #[] bound t1 h2

/-! ## Conditions of a named pattern -/

/-- A condition as written, its calls written out, and its message. -/
def Cond.inl (callN : String → List Inl → Inl) (c : Cond) : Inl × Option String := match c.body with
  | .expr e => (e.inl callN .var, c.msg)
  | .is _ _ => (default, c.msg)

/-- What the tables mean at a place of a file: the functions by their names. -/
structure Means (D : FileSt) (call : Nat → List Inl → Inl) (callN : String → List Inl → Inl) (fns : Std.HashMap String Nat) : Prop where
  file : FileOk D
  sem : Sem D call (strOf D)
  fns : FnsAre D call callN fns

theorem Means.grow {D' : FileSt} {callN : String → List Inl → Inl} {fns : Std.HashMap String Nat} (h : Means D call callN fns) (hD : FileOk D') (hl : FileLe D D')
    (hs : D'.fns.size = D.fns.size) : Means D' call callN fns :=
  ⟨hD, h.sem.grow h.file hl hs, fun f k hk => by rw [hs]; exact h.fns.lt f k hk, h.fns.eq⟩

theorem patConds_ok {env : Env} {k : Names} {L : List String} {callN : String → List Inl → Inl} (hk : NamesOk k L) : ∀ {conds : List Cond} {cs cs' : Array (PCond × Nat)}
    {t t' : LoadSt FileSt}, Means t.data call callN env.fns → patConds env k conds cs t = .ok cs' t' →
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ ∃ new, cs'.toList = cs.toList ++ new ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L →
        Alike (fun (pc : PCond × Nat) x => BodyIs κ may t'.data call (strOf t'.data) L pc.1.body pc.1.free x.1 ∧ x.2 = pc.1.msg) new (conds.map (Cond.inl callN)) := by
  intro conds
  induction conds with
  | nil => intro cs cs' t t' hM h; obtain ⟨rfl, rfl⟩ := pure_ok h; exact ⟨hM, .refl _, rfl, [], by simp, fun _ => .nil⟩
  | cons c conds ih =>
    intro cs cs' t t' hM h
    unfold patConds at h
    cases hb : c.body with
    | is x p => rw [hb] at h; cases h
    | expr e =>
      rw [hb] at h
      dsimp only at h
      obtain ⟨⟨b, w⟩, t1, h1, h2⟩ := bind_ok h
      obtain ⟨⟨kd, free⟩, t2, h3, h4⟩ := bind_ok h2
      obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
      obtain ⟨_, rfl⟩ := need_same (by unfold need at h5; exact h5)
      obtain ⟨a1, a2, a3, a4⟩ := cond_written (call := call) (str := strOf t3.data) hM.file hM.fns.lt hk h1 h3
      have hM1 := hM.grow a1 a2 a3
      obtain ⟨b1, b2, b3, new, b4, b5⟩ := ih hM1 h6
      refine ⟨b1, a2.trans b2, b3.trans a3, ({ body := b, free, msg := c.msg }, w) :: new, by rw [b4]; simp, fun {κ may} hκ => ?_⟩
      rw [List.map_cons]
      have hb1 := (a4 hκ (callN := callN) hM1.sem hM1.fns).1
      refine .cons ⟨?_, ?_⟩ (b5 hκ)
      · simp only [Cond.inl, hb]
        exact hb1.move b2 b1.file b1.sem (fun _ _ => rfl) fun i hi => strOf_le b2 hi
      · simp only [Cond.inl, hb]

theorem names_caps {caps : Array Cap} {taken : Std.HashSet String} : ∀ {k : Names} {L : List String}, NamesOk k L → (caps.toList.map (·.name)).Nodup →
    (∀ c ∈ caps, c.name ∉ L) → NamesOk (k.caps caps taken) (L ++ caps.toList.map (·.name)) ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L → (∀ c ∈ caps, κ c.name = (capSlot c).kind ∧ may c.name = !c.present) →
        KindsAre κ may (k.caps caps taken).slots (L ++ caps.toList.map (·.name)) := by
  have key : ∀ (cs : List Cap) {k : Names} {L : List String}, NamesOk k L → (cs.map (·.name)).Nodup → (∀ c ∈ cs, c.name ∉ L) →
      NamesOk (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k) (L ++ cs.map (·.name)) ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L → (∀ c ∈ cs, κ c.name = (capSlot c).kind ∧ may c.name = !c.present) →
        KindsAre κ may (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k).slots (L ++ cs.map (·.name)) := by
    intro cs
    induction cs with
    | nil => intro k L hk _ _; exact ⟨by simpa using hk, fun h _ => by simpa using h⟩
    | cons c cs ih =>
      intro k L hk hn hL
      rw [List.map_cons, List.nodup_cons] at hn
      have h1 := hk.bind (hL c List.mem_cons_self) (capSlot c)
      obtain ⟨h2, h3⟩ := ih h1 hn.2 (fun c' hc' hm => by
        rcases List.mem_append.mp hm with hm | hm
        · exact hL c' (List.mem_cons_of_mem _ hc') hm
        · rw [List.mem_singleton] at hm; exact hn.1 (hm ▸ List.mem_map.mpr ⟨c', hc', rfl⟩))
      rw [List.append_assoc] at h2 h3
      refine ⟨h2, fun {κ may} hκ hc => h3 (hκ.bind hk ?_) fun c' hc' => hc c' (List.mem_cons_of_mem _ hc')⟩
      obtain ⟨e1, e2⟩ := hc c List.mem_cons_self
      exact ⟨e1, e2.trans (by simp [capSlot])⟩
  intro k L hk hn hL
  obtain ⟨h1, h2⟩ := key caps.toList hk hn (fun c hc => hL c (Array.mem_toList_iff.mp hc))
  unfold Names.caps
  rw [← Array.foldl_toList]
  exact ⟨⟨h1.size, h1.nodup, h1.get⟩, fun hκ hc => h2 hκ fun c hc' => hc c (Array.mem_toList_iff.mp hc')⟩

/-! ## A named pattern, a function -/

theorem textsOk_data {ts : Array String} {unit off : Nat} {t t' : LoadSt FileSt} {a : Unit} (h : textsOk ts unit off t = .ok a t') : t'.data = t.data := by
  unfold textsOk at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2
  rw [← Array.forIn_toList] at h1
  refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h1
  obtain ⟨_, t2, k1, k2⟩ := bind_ok hr
  obtain ⟨_, t3, k3, k4⟩ := bind_ok k2
  obtain ⟨_, rfl⟩ := pure_ok k4
  obtain ⟨_, rfl⟩ := need_same (by unfold need at k3; exact k3)
  exact tick_ok k1

theorem textsShort_data {ts : Array String} {unit off : Nat} {t t' : LoadSt FileSt} {a : Unit} (h : textsShort ts unit off t = .ok a t') : t'.data = t.data := by
  unfold textsShort at h
  obtain ⟨_, t1, h1, h2⟩ := bind_ok h
  obtain ⟨_, rfl⟩ := pure_ok h2
  rw [← Array.forIn_toList] at h1
  refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h1
  obtain ⟨_, rfl⟩ := pure_ok (tooLarge_ite hr); rfl

theorem autoOf_data {B : Built} {unit off : Nat} {r : Auto × Nat} {t t' : LoadSt FileSt} (h : autoOf B unit off t = .ok r t') : t'.data = t.data := by
  unfold autoOf at h
  cases hp : patAuto B with
  | ok x => rw [hp] at h; obtain ⟨_, t1, h1, h2⟩ := bind_ok h; obtain ⟨_, rfl⟩ := pure_ok h2; exact tick_ok h1
  | error b => rw [hp] at h; cases b <;> cases h

/-- **A named pattern's conditions mean what is written**, for every use of it. -/
theorem loadPat_means {env : Env} {callN : String → List Inl → Inl} {off : Nat} {body : Pat} {conds : Array Cond} {P : PDef} {u : Use} {t t' : LoadSt FileSt}
    (hM : Means t.data call callN env.fns) (hp : PatsOk t.data call (strOf t.data) env.pats) (h : loadPat env off body conds t = .ok (P, u) t') :
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ ∀ ch ∈ P.checks, ∃ m, CheckIs t'.data call (strOf t'.data) ch m := by
  unfold loadPat at h
  obtain ⟨⟨facts, caps, taken⟩, t1, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨cs, t2, h2, h⟩ := bind_ok h
  obtain ⟨_, t3, h3, h⟩ := bind_ok h
  obtain ⟨_, t4, h4, h⟩ := bind_ok h
  obtain ⟨⟨ranges, unfit, own⟩, t5, h5, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨b0, t6, h6, k1⟩ := bind_ok h
  obtain ⟨rfl, rfl⟩ := get_ok h6
  obtain ⟨⟨P1, vs⟩, t7, h7, k2⟩ := bind_ok k1
  obtain ⟨⟨P2, calls⟩, t9, h8, k3⟩ := bind_ok k2
  obtain ⟨b2, t91, h91, k4⟩ := bind_ok k3
  obtain ⟨rfl, rfl⟩ := get_ok h91
  clear h k1 k2 k3
  have h := k4
  clear k4
  dsimp only at h
  obtain ⟨a1, a2, a3, a4, _, _⟩ := scopePat_names hM.file hM.fns.lt h1
  have hM1 := hM.grow a1 a2 a3
  obtain ⟨n1, n2⟩ := names_caps (caps := caps) (taken := taken) (k := {}) (L := []) ⟨rfl, .nil, by simp⟩ a4 (by simp)
  obtain ⟨b1, b2, b3, new, b4, b5⟩ := patConds_ok n1 hM1 h2
  -- The sizes and the rest leave the tables as they are.
  obtain ⟨d5, d6, d7⟩ := sizePat_data h5
  have e7 : t7.data = t6.data := by
    rw [Std.Legacy.Range.forIn_eq_forIn_range'] at h7
    refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h7
    obtain ⟨_, rfl⟩ := pure_ok hr; rfl
  have e8 : t91.data = t7.data := by
    rw [← Array.forIn_toList] at h8
    refine forIn_data (fun a b s r s' hr => ?_) _ _ _ _ _ h8
    obtain ⟨_, s1, k1, k2⟩ := bind_ok hr
    obtain ⟨⟨_, _, _⟩, s2, k3, k4⟩ := bind_ok k2
    obtain ⟨_, rfl⟩ := pure_ok k4
    exact (valueLoop_data _ k3).trans (charge_data k1)
  have e9 : t91.data = t2.data := e8.trans (e7.trans (d5.trans ((textsShort_data h4).trans (textsOk_data h3))))
  generalize (unfit <|> P2.unfit : Option String) = uf at h
  cases uf with
  | some e => exact (badRule_bind h).elim
  | none =>
    obtain ⟨B, t10, h10, h⟩ := bind_ok h
    obtain ⟨⟨Au, width⟩, t11, h11, h⟩ := bind_ok h
    obtain ⟨h12, rfl⟩ := pure_ok h
    simp only [Prod.mk.injEq] at h12
    obtain ⟨rfl, _⟩ := h12
    have e10 : t11.data = t2.data := (autoOf_data h11).trans ((buildPat_data h10).trans e9)
    rw [e10]
    have hle := a2.trans b2
    have hsz := b3.trans a3
    refine ⟨b1, hle, hsz, fun ch hch => ?_⟩
    have hp2 : PatsOk t2.data call (strOf t2.data) env.pats := fun q P hP ch hch => by
      obtain ⟨m, hm⟩ := hp q P hP ch hch
      exact ⟨m, hm.move hle b1.file b1.sem (fun _ _ => rfl) fun i hi => strOf_le hle hi⟩
    obtain ⟨g1, g2⟩ := buildPat_checks hp2 h10
    have hcsz : B.caps.size = caps.size := g2.trans (scopePat_count h1).symm
    dsimp only at hch
    split at hch
    · rcases Array.mem_push.mp hch with hch | rfl
      · exact g1 ch hch
      · -- Its own conditions, on its captures.
        let mcaps : List MCap := (List.range caps.size).map fun j => (B.caps[j]!, capIv (ranges.getD j none), caps[j]!.name)
        have hnm : mcaps.map (·.2.2) = caps.toList.map (·.name) := by
          refine List.ext_getElem (by simp [mcaps]) fun j h1 h2 => ?_
          have : j < caps.size := by simpa using h2
          simp [mcaps, this]
        have hnd : (mcaps.map (·.2.2)).Nodup := by rw [hnm]; exact a4
        have hκ : KindsAre (capKind mcaps) (fun x => (caps.toList.find? fun c => c.name == x).any fun c => !c.present) (Names.caps {} caps taken).slots ([] ++ caps.toList.map (·.name)) := by
          refine n2 (fun i x h => by simp at h) fun c hc => ?_
          obtain ⟨j, hj, rfl⟩ := Array.mem_iff_getElem.mp hc
          have hm : mcaps[j]? = some (B.caps[j]!, capIv (ranges.getD j none), caps[j].name) := by simp [mcaps, hj]
          have h1 := capOf_get hnd j _ hm
          refine ⟨?_, ?_⟩
          · rw [capKind, h1]
            have := d7 j hj
            rw [getElem!_pos caps j hj] at this
            simp only [capSlot, capIv]
            cases hr : ranges.getD j none with
            | none => rw [hr] at this; simp only [Option.isSome_none] at this; simp [← this]
            | some r => rw [hr] at this; simp only [Option.isSome_some] at this; simp [← this]
          · have : caps.toList.find? (fun c => c.name == caps[j].name) = some caps[j] := by
              have key : ∀ (l : List Cap), (l.map (·.name)).Nodup → ∀ c ∈ l, l.find? (fun d => d.name == c.name) = some c := by
                intro l
                induction l with
                | nil => intro _ c hc; cases hc
                | cons d l ih =>
                  intro hn c hc
                  rw [List.map_cons, List.nodup_cons] at hn
                  rw [List.find?_cons]
                  rcases List.mem_cons.mp hc with rfl | hc
                  · simp
                  · have : d.name ≠ c.name := fun he => hn.1 (he ▸ List.mem_map.mpr ⟨c, hc, rfl⟩)
                    rw [beq_eq_false_iff_ne.mpr this]; exact ih hn.2 c hc
              exact key _ a4 _ (by simp)
            rw [this]; rfl
        have hb := b5 hκ
        refine ⟨.conds 0 mcaps (conds.toList.map (Cond.inl callN)), .conds ?_ hnd (may := fun x => (caps.toList.find? fun c => c.name == x).any fun c => !c.present) ?_⟩
        · refine List.ext_getElem (by simp [mcaps, hcsz]) fun j h1 h2 => ?_
          have hj : j < caps.size := by simpa [mcaps] using h1
          have hj' : j < B.caps.size := by omega
          simp [mcaps, hj']
        · rw [hnm]
          have e : (cs.map (·.1)).toList = new.map (·.1) := by rw [Array.toList_map, b4]; simp
          rw [e]
          have : ∀ {l : List (PCond × Nat)} {xs : List (Inl × Option String)}, Alike (fun (pc : PCond × Nat) x => BodyIs (capKind mcaps) (fun x => (caps.toList.find? fun c => c.name == x).any fun c => !c.present) t2.data call (strOf t2.data) ([] ++ caps.toList.map (·.name)) pc.1.body pc.1.free x.1 ∧ x.2 = pc.1.msg) l xs →
              Alike (fun (pc : PCond) x => BodyIs (capKind mcaps) (fun x => (caps.toList.find? fun c => c.name == x).any fun c => !c.present) t2.data call (strOf t2.data) (caps.toList.map (·.name)) pc.body pc.free x.1 ∧ x.2 = pc.msg) (l.map (·.1)) xs := by
            intro l xs h
            induction h with
            | nil => exact .nil
            | cons h _ ih => exact .cons h ih
          exact this hb
    · exact g1 ch hch

end

end Haus.Compiled
