import Haus.Compiled.Proofs.Patterns

/-!
# The functions of a file, and the conditions of a clause in scope (rules.md §6.4, §8.2)

`loadFn_means`: a function defined is its body with the arguments for the
parameters. `kindConds_ok`: the conditions of a clause, in scope and with
their kinds, are those written, each over the names bound before it, and no
name is bound twice.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

section
variable {D : FileSt} {call : Nat → List Inl → Inl} {str : Nat → String}

/-! ## A function -/

theorem bindParams_ok {unit off : Nat} : ∀ {ps pre : List String} {slots slots' : Std.HashMap String Nat} {t t' : LoadSt FileSt},
    (∀ (x : String) i, slots[x]? = some i ↔ pre[i]? = some x) → pre.Nodup → bindParams unit off ps slots pre.length t = .ok slots' t' →
    t'.data = t.data ∧ (pre ++ ps).Nodup ∧ ∀ (x : String) i, slots'[x]? = some i ↔ (pre ++ ps)[i]? = some x := by
  intro ps
  induction ps with
  | nil => intro pre slots slots' t t' hs hn h; obtain ⟨rfl, rfl⟩ := pure_ok h; exact ⟨rfl, by simpa using hn, by simpa using hs⟩
  | cons p ps ih =>
    intro pre slots slots' t t' hs hn h
    unfold bindParams at h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    obtain ⟨_, t2, h3, h4⟩ := bind_ok h2
    obtain ⟨hc, rfl⟩ := need_same (by unfold need at h3; exact h3)
    have hp : p ∉ pre := by
      intro hm
      obtain ⟨i, hi⟩ := List.mem_iff_getElem?.mp hm
      have := (hs p i).mpr hi
      rw [Std.HashMap.contains_eq_isSome_getElem?, this] at hc; cases hc
    have hk : NamesOk { slots := Array.replicate pre.length default, names := slots } pre := ⟨by simp, hn, hs⟩
    have hk' := hk.bind hp default
    obtain ⟨g1, g2, g3⟩ := ih (pre := pre ++ [p]) (slots := slots.insert p pre.length)
      (fun x i => by have := hk'.get x i; simpa [Names.bind] using this) hk'.nodup (by simpa using h4)
    exact ⟨g1.trans (tick_ok h1), by simpa using g2, by simpa using g3⟩

theorem callsOf_fn (ds : List Def) (n : String) (off : Nat) (params : Array String) (body : Exp) :
    callsOf (ds ++ [.fn n off params body]) = fun f args => if f = n then callInl args (body.inl (callsOf ds) (paramOf params.toList args)) else callsOf ds f args := by
  unfold callsOf; rw [List.foldl_append]; rfl

theorem callsOf_other (ds : List Def) {d : Def} (h : ∀ n off params body, d ≠ .fn n off params body) : callsOf (ds ++ [d]) = callsOf ds := by
  unfold callsOf; rw [List.foldl_append]
  cases d with
  | fn n off params body => exact absurd rfl (h n off params body)
  | _ => rfl

theorem paramOf_get {params : List String} (hn : params.Nodup) {x : String} {i : Nat} (h : params[i]? = some x) (args : List Inl) :
    paramOf params args x = args.getD i default := by
  have : params.idxOf? x = some i := by
    obtain ⟨hi, hx⟩ := List.getElem?_eq_some_iff.mp h
    rw [List.idxOf?, List.findIdx?_eq_some_iff_getElem]
    refine ⟨hi, by simp [hx], fun j hj => ?_⟩
    have hne : params[j] ≠ x := by
      intro he
      have := (List.nodup_iff_pairwise_ne.mp hn)
      rw [List.pairwise_iff_getElem] at this
      exact this j i (by omega) hi hj (he.trans hx.symm)
    simpa using hne
  rw [paramOf, this]

/-- **A function is its body**, each parameter replaced by its argument (rules.md §6.4). -/
theorem loadFn_means {env : Env} {ds : List Def} {n : String} {off : Nat} {params : Array String} {body : Exp} {i : Nat} {t t' : LoadSt FileSt}
    (hM : Means t.data call (callsOf ds) env.fns) (h : loadFn env n off params body t = .ok i t') :
    FileLe t.data t'.data ∧ ∃ call', Means t'.data call' (callsOf (ds ++ [.fn n off params body])) (env.fns.insert n i) ∧
      (∀ f, f < t.data.fns.size → call' f = call f) := by
  unfold loadFn at h
  obtain ⟨slots, t1, h1, h2⟩ := bind_ok h
  obtain ⟨⟨b, w⟩, t2, h3, h4⟩ := bind_ok h2
  dsimp only at h4
  cases h4
  dsimp only
  obtain ⟨e1, hn, hs⟩ := bindParams_ok (pre := []) (by simp) .nil h1
  rw [List.nil_append] at hn hs
  rw [← e1] at hM ⊢
  obtain ⟨a1, a2, a3, a4, a5, a6⟩ := resolveExp_ok hM.file.tabs hM.fns.lt h3
  have hD2 := hM.file.same a1 a2 a3
  have hsz : t2.data.fns.size = t1.data.fns.size := by
    refine Nat.le_antisymm (Nat.le_of_not_lt fun hlt => ?_) a2.size
    have := a3 t1.data.fns.size
    rw [getElem?_of_lt hlt, Array.getElem?_eq_none (Nat.le_refl _)] at this; cases this
  have S2 := hM.sem.grow hM.file a2 hsz
  let F : Fn := { name := n, off, arity := params.size, body := b, weight := w }
  let D' : FileSt := { t2.data with fnNodes := t2.data.fnNodes + bodySteps b + 1, fns := t2.data.fns.push F }
  have hle : FileLe t2.data D' := ⟨fun _ _ h => h, fun _ _ h => h, fun _ _ h => h, by simp [D'], fun f G hG => ⟨G, getElem?_push_some hG, rfl, rfl, fun _ h => ⟨h, rfl⟩⟩⟩
  have htab : TabsOk D' := a1.congr rfl rfl rfl rfl
  have hwf : BodyWF t2.data t2.data.fns.size params.size b := .of_reads a4 a5 a6
    (fun x i h => by have := (List.getElem?_eq_some_iff.mp ((hs x i).mp h)).1; simpa using this) fun f i h => by rw [hsz]; exact hM.fns.lt f i h
  have back : ∀ (f : Nat) G, D'.fns[f]? = some G → (t2.data.fns[f]? = some G ∧ f < t2.data.fns.size) ∨ (f = t2.data.fns.size ∧ G = F) := by
    intro f G hG
    simp only [D'] at hG
    rw [Array.getElem?_push] at hG
    split at hG
    · cases hG; exact .inr ⟨by assumption, rfl⟩
    · exact .inl ⟨hG, (Array.getElem?_eq_some_iff.mp hG).1⟩
  have hD' : FileOk D' := by
    refine ⟨htab, fun f G hG => ?_, fun f G ps r hG hk => ?_⟩
    · rcases back f G hG with ⟨h, _⟩ | ⟨rfl, rfl⟩
      · exact (hD2.wf f G h).mono hle htab
      · exact hwf.mono hle htab
    · rcases back f G hG with ⟨h, _⟩ | ⟨rfl, rfl⟩
      · obtain ⟨g1, ks, g2, g3⟩ := hD2.kinded f G ps r h hk; exact ⟨g1, ks, g2.mono hle, g3⟩
      · cases hk
  let call' : Nat → List Inl → Inl := fun f => if f = t2.data.fns.size then fun args => callInl args (rootInl call (strOf t2.data) (args.getD · default) b) else call f
  have hold : ∀ f, f < t2.data.fns.size → call' f = call f := fun f hf => by simp only [call']; rw [ite_eq_right (by omega)]
  have hstr : strOf D' = strOf t2.data := rfl
  refine ⟨a2.trans hle, call', ⟨hD', ⟨fun f G hG args => ?_, fun i s n h => by rw [strOf, h]; rfl⟩, ⟨fun f k hk => ?_, fun f k hk => ?_⟩⟩, fun f hf => hold f (by omega)⟩
  · rcases back f G hG with ⟨h, hlt⟩ | ⟨rfl, rfl⟩
    · rw [hold f hlt, S2.call f G h, hstr]
      congr 1
      exact (rootInl_congr (hD2.wf f G h) hold fun _ _ => rfl).symm
    · simp only [call', ↓reduceIte]
      congr 1
      exact (rootInl_congr hwf hold fun _ _ => rfl).symm
  · rw [Std.HashMap.getElem?_insert] at hk
    show k < (t2.data.fns.push F).size
    rw [Array.size_push]
    split at hk
    · cases hk; omega
    · have := hM.fns.lt f k hk; omega
  · rw [Std.HashMap.getElem?_insert] at hk
    rw [callsOf_fn]
    split at hk
    · next he =>
      rw [beq_iff_eq] at he; subst he; cases hk
      funext args
      simp only [call', ↓reduceIte]
      congr 1
      exact resolved_inl S2 a4 a5 a6 (fun x j hx => (paramOf_get hn ((hs x j).mp hx) args).symm) hM.fns.eq
    · next he =>
      have hne : ¬ f = n := fun h => he (by simp [h])
      funext args
      rw [hold k (by have := hM.fns.lt f k hk; omega), hM.fns.eq f k hk]
      simp only [hne, ↓reduceIte]

/-! ## The conditions of a clause -/

/-- The conditions of a clause in scope and with their kinds are those written, `names` the names bound before; the first `nA` are arguments. -/
def ItemsWritten (κ : String → Kind) (may : String → Bool) (D : FileSt) (call : Nat → List Inl → Inl) (str : Nat → String) (callN : String → List Inl → Inl) (nA : Nat) :
    List String → List Cond → List KItem → Prop
  | _, [], [] => True
  | L, cd :: cds, .expr body free _ fs msg _ :: its => (∃ e, cd.body = .expr e ∧ BodyIs κ may D call str L body free (e.inl callN .var)) ∧ msg = cd.msg ∧
      (∀ a ∈ fs, a < nA) ∧ ItemsWritten κ may D call str callN nA L cds its
  | L, cd :: cds, .is a p _ caps _ msg _ :: its => (∃ x, cd.body = .is x p ∧ L[a]? = some x) ∧ msg = cd.msg ∧ a < nA ∧
      ItemsWritten κ may D call str callN nA (L ++ caps.toList.map (·.name)) cds its
  | _, _, _ => False

theorem ItemsWritten.are {κ : String → Kind} {may : String → Bool} {callN : String → List Inl → Inl} {nA : Nat} : ∀ {its : List KItem} {L : List String} {cds : List Cond},
    ItemsWritten κ may D call str callN nA L cds its → ItemsAre κ may D call str nA L its := by
  intro its
  induction its with
  | nil => intro L cds _; trivial
  | cons it its ih =>
    intro L cds h
    cases cds with
    | nil => cases it <;> exact h.elim
    | cons cd cds =>
      cases it with
      | expr _ _ _ _ _ _ => obtain ⟨⟨e, _, h1⟩, _, h2, h3⟩ := h; exact ⟨⟨_, h1⟩, h2, ih h3⟩
      | is _ _ _ _ _ _ _ => obtain ⟨_, _, h2, h3⟩ := h; exact ⟨h2, ih h3⟩

/-- The conditions written out are those of the clause, each with its message. -/
def WrittenAs (callN : String → List Inl → Inl) : List Cond → List MItem → Prop
  | [], [] => True
  | cd :: cds, .expr x _ msg :: ms => (∃ e, cd.body = .expr e ∧ x = e.inl callN .var) ∧ msg = cd.msg ∧ WrittenAs callN cds ms
  | cd :: cds, .is arg _ _ _ msg :: ms => (∃ p, cd.body = .is arg p) ∧ msg = cd.msg ∧ WrittenAs callN cds ms
  | _, _ => False

theorem written_of {κ : String → Kind} {may : String → Bool} {callN : String → List Inl → Inl} {nA : Nat} {env : Env} : ∀ {its : List KItem} {L : List String} {cds : List Cond}
    {ms : List MItem}, ItemsWritten κ may D call str callN nA L cds its → Mean κ may D call str env L its ms → WrittenAs callN cds ms := by
  intro its
  induction its with
  | nil =>
    intro L cds ms h hm
    cases cds with
    | nil => cases ms with | nil => trivial | cons _ _ => exact hm.elim
    | cons _ _ => exact h.elim
  | cons it its ih =>
    intro L cds ms h hm
    cases cds with
    | nil => cases it <;> exact h.elim
    | cons cd cds =>
      cases ms with
      | nil => cases it <;> exact hm.elim
      | cons m ms =>
        cases it with
        | expr _ _ _ _ _ _ =>
          cases m with
          | is _ _ _ _ _ => exact hm.elim
          | expr x fl msg =>
            obtain ⟨⟨e, h1, h2⟩, h3, _, h4⟩ := h
            obtain ⟨g1, _, g3, g4⟩ := hm
            obtain ⟨_, _, _, _, rfl⟩ := g1
            obtain ⟨_, _, _, _, e2⟩ := h2
            exact ⟨⟨e, h1, e2.symm⟩, g3.trans h3, ih h4 g4⟩
        | is a p _ caps _ _ _ =>
          cases m with
          | expr _ _ _ => exact hm.elim
          | is arg bound checks mcaps msg =>
            obtain ⟨⟨x, h1, h2⟩, h3, _, h4⟩ := h
            obtain ⟨g1, _, g3, _, g4⟩ := hm
            have : L[a]! = x := by simp [List.getElem!_eq_getElem?_getD, h2]
            exact ⟨⟨p, by rw [g1, this]; exact h1⟩, g3.trans h3, ih h4 g4⟩

/-- The captures of the conditions have the kinds `κ`, and only those that may be absent are in `may`. -/
def CapsKinds (κ : String → Kind) (may : String → Bool) (its : List KItem) : Prop :=
  ∀ c ∈ its.flatMap KItem.caps, κ c.name = (capSlot c).kind ∧ may c.name = !c.present

/-- The names that were taken before don't matter to `Names.caps`, which is given all of them. -/
theorem caps_fresh (k : Names) (caps : Array Cap) (taken : Std.HashSet String) :
    Names.caps { slots := k.slots, names := k.names } caps taken = k.caps caps taken := by
  have key : ∀ (cs : List Cap) (k k' : Names), k.slots = k'.slots → k.names = k'.names →
      (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k).slots = (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k').slots ∧
      (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k).names = (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k').names := by
    intro cs
    induction cs with
    | nil => intro k k' h1 h2; exact ⟨h1, h2⟩
    | cons c cs ih => intro k k' h1 h2; exact ih _ _ (by simp [Names.bind, h1]) (by simp [Names.bind, h1, h2])
  obtain ⟨h1, h2⟩ := key caps.toList { slots := k.slots, names := k.names } k rfl rfl
  unfold Names.caps
  rw [← Array.foldl_toList, ← Array.foldl_toList]
  dsimp only
  rw [h1, h2]

theorem kindConds_ok {env : Env} {all : Std.HashMap String Nat} {floats : Std.HashMap String Nat} {callN : String → List Inl → Inl} {nA : Nat}
    (hfl : ∀ (x : String) a, floats[x]? = some a → a < nA) : ∀ {cds : List Cond} {k : Names} {L : List String} {items items' : Array KItem} {t t' : LoadSt FileSt},
    Means t.data call callN env.fns → NamesOk k L → (∀ x ∈ L, k.taken.contains x = true) → (∀ j, nA ≤ j → j < k.slots.size → k.slots[j]!.capture = true) →
    kindConds env all floats cds k items t = .ok items' t' →
    Means t'.data call callN env.fns ∧ FileLe t.data t'.data ∧ t'.data.fns.size = t.data.fns.size ∧ ∃ new, items'.toList = items.toList ++ new ∧ (clauseNames L new).Nodup ∧
      ∀ {κ : String → Kind} {may : String → Bool}, KindsAre κ may k.slots L → CapsKinds κ may new → ItemsWritten κ may t'.data call (strOf t'.data) callN nA L cds new := by
  intro cds
  induction cds with
  | nil =>
    intro k L items items' t t' hM hk _ _ h
    obtain ⟨rfl, rfl⟩ := pure_ok h
    exact ⟨hM, .refl _, rfl, [], by simp, by simpa [clauseNames] using hk.nodup, fun _ _ => trivial⟩
  | cons cd cds ih =>
    intro k L items items' t t' hM hk ht hcap h
    unfold kindConds at h
    obtain ⟨_, t1, h1, h2⟩ := bind_ok h
    have e1 := tick_ok h1
    rw [← e1] at hM ⊢
    clear h h1 e1
    cases hb : cd.body with
    | is x p =>
      rw [hb] at h2
      dsimp only at h2
      rw [Std.HashMap.get?_eq_getElem?] at h2
      cases hx : k.names[x]? with
      | none => rw [hx] at h2; cases h2
      | some a =>
        rw [hx] at h2
        dsimp only at h2
        obtain ⟨hc, h3⟩ := guard_ok h2
        obtain ⟨⟨facts, caps, taken⟩, t2, h4, h5⟩ := bind_ok h3
        replace h5 : kindConds env all floats cds (k.caps caps taken) _ t2 = _ := (congrArg (fun k => kindConds env all floats cds k _ t2) (caps_fresh k caps taken)).symm.trans h5
        obtain ⟨a1, a2, a3, a4, a5, a6⟩ := scopePat_names hM.file hM.fns.lt h4
        have hdis : ∀ c ∈ caps, c.name ∉ L := fun c hc' hm => by
          have := (a6 c hc').1; rw [ht _ hm] at this; cases this
        obtain ⟨n1, n2⟩ := names_caps (taken := taken) hk a4 hdis
        have ha := (hk.get x a).mp hx
        have hlt : a < L.length := (List.getElem?_eq_some_iff.mp ha).1
        have haA : a < nA := by
          refine Nat.lt_of_not_le fun hle => hc ?_
          rw [hcap a hle (by rw [hk.size]; exact hlt)]; rfl
        have hcap' : ∀ j, nA ≤ j → j < (k.caps caps taken).slots.size → (k.caps caps taken).slots[j]!.capture = true := by
          intro j hj hjs
          have key : ∀ (cs : List Cap) (k : Names), (∀ j, nA ≤ j → j < k.slots.size → k.slots[j]!.capture = true) →
              ∀ j, nA ≤ j → j < (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k).slots.size → (cs.foldl (fun (k : Names) c => k.bind c.name (capSlot c)) k).slots[j]!.capture = true := by
            intro cs
            induction cs with
            | nil => intro k h; exact h
            | cons c cs ih =>
              intro k h
              refine ih _ fun j hj hjs => ?_
              show (k.slots.push (capSlot c))[j]!.capture = true
              have hjs' : j < k.slots.size + 1 := by simpa [Names.bind] using hjs
              by_cases hlt : j < k.slots.size
              · rw [getElem!_push_lt hlt]; exact h j hj hlt
              · have : j = k.slots.size := by omega
                subst this; rw [getElem!_push_eq]; rfl
          unfold Names.caps at hjs ⊢
          rw [← Array.foldl_toList] at hjs ⊢
          exact key _ k hcap j hj hjs
        obtain ⟨b1, b2, b3, new, b4, b5, b6⟩ := ih (hM.grow a1 a2 a3) n1 (fun y hy => by
            show taken.contains y = true
            rcases List.mem_append.mp hy with hy | hy
            · exact a5 y (ht y hy)
            · obtain ⟨c, hc', rfl⟩ := List.mem_map.mp hy; exact (a6 c (Array.mem_toList_iff.mp hc')).2) hcap' h5
        refine ⟨b1, a2.trans b2, b3.trans a3, .is a p facts.back! caps (Len.min facts.back!.bound (wholeBound p all)) cd.msg cd.off :: new, by rw [b4]; simp, ?_, fun {κ may} hκ hcs => ?_⟩
        · simpa [clauseNames, KItem.caps] using b5
        · refine ⟨⟨x, hb, ha⟩, rfl, haA, b6 (n2 hκ fun c hc' => hcs c ?_) fun c hc' => hcs c ?_⟩
          · rw [List.flatMap_cons]; exact List.mem_append_left _ (Array.mem_toList_iff.mpr hc')
          · rw [List.flatMap_cons]; exact List.mem_append_right _ hc'
    | expr e =>
      rw [hb] at h2
      dsimp only at h2
      obtain ⟨⟨b, w⟩, t2, h3, h4⟩ := bind_ok h2
      obtain ⟨⟨kd, free⟩, t3, h5, h6⟩ := bind_ok h4
      obtain ⟨_, h7⟩ := guard_ok h6
      obtain ⟨a1, a2, a3, a4⟩ := cond_written (call := call) (str := strOf t3.data) hM.file hM.fns.lt hk h3 h5
      have hM1 := hM.grow a1 a2 a3
      obtain ⟨b1, b2, b3, new, b4, b5, b6⟩ := ih hM1 hk ht hcap h7
      refine ⟨b1, a2.trans b2, b3.trans a3, .expr b free w (if floats.isEmpty then #[] else (namesIn e).toArray.filterMap floats.get?) cd.msg cd.off :: new, by rw [b4]; simp, ?_, fun {κ may} hκ hcs => ?_⟩
      · simpa [clauseNames, KItem.caps] using b5
      · refine ⟨⟨e, hb, ?_⟩, rfl, fun a ha => ?_, b6 hκ fun c hc' => hcs c ?_⟩
        · exact (a4 hκ (callN := callN) hM1.sem hM1.fns).1.move b2 b1.file b1.sem (fun _ _ => rfl) fun i hi => strOf_le b2 hi
        · split at ha
          · simp at ha
          · obtain ⟨y, _, hy⟩ := Array.mem_filterMap.mp ha
            rw [Std.HashMap.get?_eq_getElem?] at hy; exact hfl y a hy
        · rw [List.flatMap_cons]; exact List.mem_append_right _ hc'

end

end Haus.Compiled
