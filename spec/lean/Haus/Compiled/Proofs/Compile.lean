import Haus.Compiled.Proofs.Programs

/-!
# Conditions compiled (rules.md §7.2, §6.5)

`valueOf_ok`: the value that `valueOf` gives a condition is what the
condition means with its calls written out (`Den`), and the program's 64-bit
check has found nothing exactly when it had found nothing before and the
condition, its calls written out, passes the check. So sharing changes
neither.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/--
The value `v` of a program is the expression `x`: in its interval (`ι` those
of the names), as a literal, and in what it computes, whenever the arguments
and captures `lam` are the values `ρ` of the names (`A`).
-/
structure Den (D : FileSt) (κ : String → Kind) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (P : Prog) (v : Nat) (x : Inl) : Prop where
  lt : v < P.vals.size
  /-- An integer or a condition, by the kinds `κ` of the names, has none of an argument's characters. -/
  org : x.kind κ = .int ∨ x.kind κ = .bool → P.vals[v]!.origin = none
  iv : P.iv v = x.iv ι
  lit : P.lit v = x.lit?
  val : ∀ lam ρ, A lam ρ → (P.sem D.psets lam)[v]!.plain = x.eval ρ

/-- The arguments and captures that a value rests on are among `L`. -/
inductive Within (P : Prog) (L : Key → Prop) : Nat → Prop
  | arg {v i : Nat} : v < P.vals.size → P.vals[v]!.key = .arg i → L (.arg i) → Within P L v
  | cap {v i : Nat} : v < P.vals.size → P.vals[v]!.key = .cap i → L (.cap i) → Within P L v
  | num {v : Nat} {d : DNum} : v < P.vals.size → P.vals[v]!.key = .num d → Within P L v
  | str {v i : Nat} : v < P.vals.size → P.vals[v]!.key = .str i → Within P L v
  | op {v : Nat} {o : Op} : v < P.vals.size → P.vals[v]!.key = .op o → (∀ a ∈ o.operands, Within P L a) → Within P L v

theorem Within.lt {P : Prog} {L : Key → Prop} {v : Nat} (h : Within P L v) : v < P.vals.size := by cases h <;> assumption

theorem Within.le {P P' : Prog} {L : Key → Prop} {v : Nat} (hl : P.Le P') (h : Within P L v) : Within P' L v := by
  induction h with
  | arg h1 h2 h3 => exact .arg (Nat.lt_of_lt_of_le h1 hl.1) (by rw [hl.get h1]; exact h2) h3
  | cap h1 h2 h3 => exact .cap (Nat.lt_of_lt_of_le h1 hl.1) (by rw [hl.get h1]; exact h2) h3
  | num h1 h2 => exact .num (Nat.lt_of_lt_of_le h1 hl.1) (by rw [hl.get h1]; exact h2)
  | str h1 h2 => exact .str (Nat.lt_of_lt_of_le h1 hl.1) (by rw [hl.get h1]; exact h2)
  | op h1 h2 _ ih => exact .op (Nat.lt_of_lt_of_le h1 hl.1) (by rw [hl.get h1]; exact h2) ih

theorem Within.back {D : FileSt} {P P' : Prog} {L : Key → Prop} (hP : ProgOk D P) (hl : P.Le P') : ∀ {v : Nat}, v < P.vals.size →
    Within P' L v → Within P L v := by
  intro v hv h
  induction h with
  | arg h1 h2 h3 => exact .arg hv (by rw [← hl.get hv]; exact h2) h3
  | cap h1 h2 h3 => exact .cap hv (by rw [← hl.get hv]; exact h2) h3
  | num h1 h2 => exact .num hv (by rw [← hl.get hv]; exact h2)
  | str h1 h2 => exact .str hv (by rw [← hl.get hv]; exact h2)
  | op h1 h2 _ ih =>
    rw [hl.get hv] at h2
    exact .op hv h2 fun a ha => ih a ha (Nat.lt_trans (hP.operand hv h2 a ha) hv)

theorem Within.mono {P : Prog} {L L' : Key → Prop} (h : ∀ k, L k → L' k) {v : Nat} (hw : Within P L v) : Within P L' v := by
  induction hw with
  | arg h1 h2 h3 => exact .arg h1 h2 (h _ h3)
  | cap h1 h2 h3 => exact .cap h1 h2 (h _ h3)
  | num h1 h2 => exact .num h1 h2
  | str h1 h2 => exact .str h1 h2
  | op h1 h2 _ ih => exact .op h1 h2 ih

variable {D : FileSt} {κ : String → Kind} {ι : String → Option Iv} {A : (Key → V) → (String → V) → Prop}

theorem lit_get {P P' : Prog} {v : Nat} (h : P'.vals[v]! = P.vals[v]!) : P'.lit v = P.lit v := by simp only [Prog.lit, h]

theorem Den.le {P P' : Prog} (hP : ProgOk D P) (hP' : ProgOk D P') (hl : P.Le P') {v : Nat} {x : Inl} (h : Den D κ ι A P v x) :
    Den D κ ι A P' v x :=
  ⟨Nat.lt_of_lt_of_le h.lt hl.1, fun hk => by rw [hl.get h.lt]; exact h.org hk, by rw [Prog.iv, hl.get h.lt]; exact h.iv, by rw [lit_get (hl.get h.lt)]; exact h.lit,
    fun lam ρ ha => by rw [hP.sem_le hP' hl lam v h.lt]; exact h.val lam ρ ha⟩

theorem Den.back {P P' : Prog} (hP : ProgOk D P) (hP' : ProgOk D P') (hl : P.Le P') {v : Nat} {x : Inl} (hv : v < P.vals.size)
    (h : Den D κ ι A P' v x) : Den D κ ι A P v x :=
  ⟨hv, fun hk => by rw [← hl.get hv]; exact h.org hk, by rw [← h.iv, Prog.iv, Prog.iv, hl.get hv], by rw [← h.lit, lit_get (hl.get hv)],
    fun lam ρ ha => by rw [← hP.sem_le hP' hl lam v hv]; exact h.val lam ρ ha⟩

/-- A call stands for its body's value: its arguments are only checked. -/
theorem Den.callInl {P : Prog} {v : Nat} {x : Inl} (args : List Inl) (h : Den D κ ι A P v x) : Den D κ ι A P v (callInl args x) :=
  ⟨h.lt, by rw [callInl_kind]; exact h.org, by rw [callInl_iv]; exact h.iv, by rw [callInl_lit]; exact h.lit, fun lam ρ ha => by rw [callInl_eval]; exact h.val lam ρ ha⟩

/-- A number literal is what is written, whichever literal of that value came first. -/
theorem Den.num {P : Prog} (hP : ProgOk D P) {r : Nat} {d : Dec} (h : ∃ w, P.vals[r]? = some w ∧ w.key = .num d.dnum) :
    Den D κ ι A P r (.num d) := by
  obtain ⟨w, h1, h2⟩ := h
  have hi := hP.info r w h1
  unfold InfoOk at hi
  rw [h2] at hi
  have hw := getElem!_of_getElem? h1
  refine ⟨lt_of_getElem? h1, fun _ => by rw [hw]; exact hi.2.2, by rw [Prog.iv, hw]; exact hi.1, by rw [Prog.lit, hw, h2, hi.2.1]; rfl, fun lam ρ _ => ?_⟩
  rw [hP.sem_const lam r (lt_of_getElem? h1) _ (by rw [Prog.const, hw]; exact hi.2.1)]; rfl

theorem Den.str {P : Prog} (hP : ProgOk D P) {r id : Nat} {s : String} (hs : D.strs[id]? = some (s, s.length))
    (h : ∃ w, P.vals[r]? = some w ∧ w.key = .str id) : Den D κ ι A P r (.str s) := by
  obtain ⟨w, h1, h2⟩ := h
  have hi := hP.info r w h1
  unfold InfoOk at hi
  rw [h2] at hi
  obtain ⟨h3, h6, s', h4, h5⟩ := hi
  rw [hs] at h4; cases h4
  have hw := getElem!_of_getElem? h1
  refine ⟨lt_of_getElem? h1, fun _ => by rw [hw]; exact h6, by rw [Prog.iv, hw]; exact h3, by rw [Prog.lit, hw, h2]; rfl, fun lam ρ _ => ?_⟩
  rw [hP.sem_const lam r (lt_of_getElem? h1) _ (by rw [Prog.const, hw]; exact h5)]; rfl

/-- An operation is what its operands make. -/
theorem Den.op {P : Prog} (hP : ProgOk D P) {r : Nat} {o : Op} {x : Inl} (h : ∃ w, P.vals[r]? = some w ∧ w.key = .op o)
    (hiv : o.interval P.iv P.lit = x.iv ι) (hl : x.lit? = none)
    (ho : x.kind κ = .int ∨ x.kind κ = .bool → (o.origin fun a => P.vals[a]!.origin) = none)
    (hv : ∀ lam ρ, A lam ρ → (o.run D.psets ((P.sem D.psets lam)[·]!)).plain = x.eval ρ) : Den D κ ι A P r x := by
  obtain ⟨w, h1, h2⟩ := h
  have hi := hP.info r w h1
  unfold InfoOk at hi
  rw [h2] at hi
  have hw := getElem!_of_getElem? h1
  refine ⟨lt_of_getElem? h1, fun hk => by rw [hw, hi.2.2.2.1]; exact ho hk, by rw [Prog.iv, hw, hi.2.1]; exact hiv, by rw [Prog.lit, hw, h2, hl], fun lam ρ ha => ?_⟩
  rw [hP.sem_node lam (lt_of_getElem? h1), hw, VInfo.at, h2]
  exact hv lam ρ ha

theorem Within.of_op {P : Prog} {L : Key → Prop} {r : Nat} {o : Op} (h : ∃ w, P.vals[r]? = some w ∧ w.key = .op o)
    (ho : ∀ a ∈ o.operands, Within P L a) : Within P L r := by
  obtain ⟨w, h1, h2⟩ := h
  exact .op (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2) ho

/-- What a node of a body becomes: a value that is the node, whatever the slots stand for, and the check of the node. -/
def NodeOk (κ : String → Kind) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P P' : Prog) (slots vals : Array Nat) (body : Array RNode) (free : Array Bool)
    (ns i r : Nat) : Prop :=
  ProgOk D P' ∧ P.Le P' ∧ r < P'.vals.size ∧
    (∀ L : Key → Prop, (∀ j, j < ns → Within P L slots[j]!) → (∀ a ∈ body[i]!.kids, Within P L vals[a]!) → Within P' L r) ∧
    ∃ ok : Prop, (P'.unfit = none ↔ P.unfit = none ∧ ok) ∧ ∀ (slot : Nat → Inl) (X : Array Inl),
      (∀ j, j < ns → Den D κ ι A P slots[j]! (slot j)) → (∀ a ∈ body[i]!.kids, Den D κ ι A P vals[a]! X[a]!) →
      X[i]! = nodeInl call str slot X body[i]! →
      Den D κ ι A P' r X[i]! ∧ (ok ↔ NodeFits κ ι D call str X body free i)

def ELit.inl : ELit → Inl
  | .num d => .num d
  | .str s => .str s

theorem ivFits_none : IvFits none := fun _ h => by cases h
theorem ivFits_len : IvFits (some Iv.len) := fun _ h => by cases h; rfl

theorem nodeValue_ok {κ : String → Kind} {call : Nat → List Inl → Inl} {str : Nat → String} {P P' : Prog}
    {slots vals : Array Nat} {body : Array RNode} {free : Array Bool} {nf ns i r : Nat} (hD : FileOk D) (S : Sem D call str)
    (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k)) (hP : ProgOk D P) (hw : body[i]!.WF D nf ns body)
    (hc : body[i]!.call? = none) (hs : ∀ j, j < ns → slots[j]! < P.vals.size) (hv : ∀ a ∈ body[i]!.kids, vals[a]! < P.vals.size)
    (h : nodeValue D.psets D.strs P slots vals free[i]! body[i]! = (r, P')) :
    NodeOk κ ι A D call str P P' slots vals body free ns i r := by
  -- An operation on values the program has.
  have op : ∀ {o : Op}, (∀ a ∈ o.operands, a < P.vals.size) → OpOk D P o →
      P.op D.psets o = (r, P') →
      (∀ L : Key → Prop, (∀ j, j < ns → Within P L slots[j]!) → (∀ a ∈ body[i]!.kids, Within P L vals[a]!) → ∀ a ∈ o.operands, Within P L a) →
      (∀ (slot : Nat → Inl) (X : Array Inl), (∀ j, j < ns → Den D κ ι A P' slots[j]! (slot j)) →
        (∀ a ∈ body[i]!.kids, Den D κ ι A P' vals[a]! X[a]!) → X[i]! = nodeInl call str slot X body[i]! →
        o.interval P'.iv P'.lit = (nodeInl call str slot X body[i]!).iv ι ∧ (nodeInl call str slot X body[i]!).lit? = none ∧
        (∀ lam ρ, A lam ρ → (o.run D.psets ((P'.sem D.psets lam)[·]!)).plain = (nodeInl call str slot X body[i]!).eval ρ) ∧
        (IvFits ((nodeInl call str slot X body[i]!).iv ι) ↔ NodeFits κ ι D call str X body free i)) →
      (hor : ∀ f, o.origin f = none := by intro _; rfl) →
      NodeOk κ ι A D call str P P' slots vals body free ns i r := by
    intro o h1 h2 h3 h4 h5 hor
    obtain ⟨g1, g2, g3, g4⟩ := op_prog hP h1 h2 h3
    refine ⟨g1, g2, lt_of_getElem? g3.choose_spec.1, fun L hL hK => .of_op g3 fun a ha => (h4 L hL hK a ha).le g2, _, g4,
      fun slot X hS hX hx => ?_⟩
    obtain ⟨k1, k2, k3, k4⟩ := h5 slot X (fun j hj => (hS j hj).le hP g1 g2) (fun a ha => (hX a ha).le hP g1 g2) hx
    rw [hx]
    have d := Den.op (κ := κ) g1 g3 k1 k2 (fun _ => hor _) k3
    exact ⟨d, by rw [d.iv]; exact k4⟩
  have ok : ∀ {lam ρ}, A lam ρ → ProgOk D P' → ∀ v, v < P'.vals.size → VOk D (P'.sem D.psets lam)[v]! :=
    fun ha hP' v hv => hP'.sem_ok (hA _ _ ha) v hv
  unfold NodeFits at op
  cases hn : body[i]! with
  | call f as => rw [hn] at hc; cases hc
  | num d =>
    rw [hn] at h
    obtain ⟨g1, g2, g3, g4⟩ := num_prog hP h
    have d := Den.num (κ := κ) (ι := ι) (A := A) g1 g3
    unfold NodeOk NodeFits
    rw [hn]
    refine ⟨g1, g2, d.lt, fun L _ _ => ?_, _, g4, fun slot X _ _ hx => ⟨by rw [hx]; exact d, Iff.rfl⟩⟩
    obtain ⟨w, h1, h2⟩ := g3
    exact .num (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
  | str id =>
    rw [hn] at h hw
    obtain ⟨s, hs'⟩ := hw
    rw [show nodeValue D.psets D.strs P slots vals free[i]! (.str id) = P.str id D.strs[id]! from rfl, getElem!_of_getElem? hs'] at h
    obtain ⟨g1, g2, g3, g4⟩ := str_prog hP hs' h
    have d := Den.str (κ := κ) (ι := ι) (A := A) g1 hs' g3
    unfold NodeOk NodeFits
    rw [hn]
    refine ⟨g1, g2, d.lt, fun L _ _ => ?_, True, by rw [g4]; simp, fun slot X _ _ hx => ⟨?_, Iff.rfl⟩⟩
    · obtain ⟨w, h1, h2⟩ := g3
      exact .str (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
    · rw [hx]; simp only [nodeInl, S.str _ _ _ hs']; exact d
  | slot j | name j =>
    rw [hn] at h hw
    cases h
    unfold NodeOk NodeFits
    rw [hn]
    exact ⟨hP, .refl _, hs j hw, fun L hL _ => hL j hw, True, by simp, fun slot X hS _ hx => ⟨by rw [hx]; exact hS j hw, Iff.rfl⟩⟩
  | paren a =>
    rw [hn] at h hv
    cases h
    unfold NodeOk NodeFits
    rw [hn]
    have ha : a ∈ (RNode.paren a).kids := by simp [RNode.kids]
    exact ⟨hP, .refl _, hv a ha, fun L _ hK => hK a ha, True, by simp, fun slot X _ hX hx => ⟨by rw [hx]; exact hX a ha, Iff.rfl⟩⟩
  | has j =>
    rw [hn] at op h hw
    refine op (by simp only [Op.operands, List.mem_singleton]; rintro a rfl; exact hs j hw) (by exact trivial) h
      (fun L hL _ a ha => by simp only [Op.operands, List.mem_singleton] at ha; subst ha; exact hL j hw) fun slot X hS _ _ => ?_
    refine ⟨rfl, rfl, fun lam ρ ha => ?_, iff_true_intro ivFits_none⟩
    simp only [Op.run, nodeInl, Inl.eval, ← (hS j hw).val lam ρ ha]
    generalize (P'.sem D.psets lam)[slots[j]!]! = v
    cases v <;> rfl
  | len a =>
    rw [hn] at op h hv
    have ha : a ∈ (RNode.len a).kids := by simp [RNode.kids]
    refine op (by simp only [Op.operands, List.mem_singleton]; rintro b rfl; exact hv a ha) (by exact rfl) h
      (fun L _ hK b hb => by simp only [Op.operands, List.mem_singleton] at hb; subst hb; exact hK a ha) fun slot X _ hX _ => ?_
    refine ⟨rfl, rfl, fun lam ρ hl => ?_, iff_true_intro ivFits_len⟩
    simp only [Op.run, nodeInl, Inl.eval, ← (hX a ha).val lam ρ hl]
    generalize (P'.sem D.psets lam)[vals[a]!]! = v
    cases v <;> rfl
  | neg a =>
    rw [hn] at op h hv
    have ha : a ∈ (RNode.neg a).kids := by simp [RNode.kids]
    refine op (by simp only [Op.operands, List.mem_singleton]; rintro b rfl; exact hv a ha) (by exact trivial) h
      (fun L _ hK b hb => by simp only [Op.operands, List.mem_singleton] at hb; subst hb; exact hK a ha) fun slot X _ hX hx => ?_
    refine ⟨by simp only [Op.interval, nodeInl, Inl.iv, (hX a ha).iv], rfl, fun lam ρ hl => ?_, by rw [hx]⟩
    simp only [Op.run, nodeInl, Inl.eval, ← (hX a ha).val lam ρ hl, plain_int]
    generalize ((P'.sem D.psets lam)[vals[a]!]!).int? = n
    cases n <;> rfl
  | not a =>
    rw [hn] at op h hv
    have ha : a ∈ (RNode.not a).kids := by simp [RNode.kids]
    refine op (by simp only [Op.operands, List.mem_singleton]; rintro b rfl; exact hv a ha) (by exact trivial) h
      (fun L _ hK b hb => by simp only [Op.operands, List.mem_singleton] at hb; subst hb; exact hK a ha) fun slot X _ hX _ => ?_
    refine ⟨rfl, rfl, fun lam ρ hl => ?_, iff_true_intro ivFits_none⟩
    simp only [Op.run, nodeInl, Inl.eval, ← (hX a ha).val lam ρ hl, plain_isTrue]; rfl
  | set a ls s =>
    rw [hn] at h hv hw
    have ha : a ∈ (RNode.set a ls s).kids := by simp [RNode.kids]
    -- Its literals are checked first.
    obtain ⟨c1, c2, c3⟩ := checkSet_prog (v := vals[a]!) hP hw
    simp only [nodeValue] at h
    obtain ⟨k1, k2, k3, k4⟩ := op_prog c1 (o := .set vals[a]! s ls.size)
      (by simp only [Op.operands, List.mem_singleton]; rintro b rfl; exact Nat.lt_of_lt_of_le (hv a ha) c2.1)
      (by obtain ⟨S, _, h1, _⟩ := hw; exact ⟨S, h1⟩) h
    have hle := c2.trans k2
    unfold NodeOk NodeFits
    rw [hn]
    refine ⟨k1, hle, lt_of_getElem? k3.choose_spec.1, fun L _ hK => .of_op k3 (fun b hb => ?_), _, by rw [k4, c3, and_assoc], fun slot X _ hX hx => ?_⟩
    · simp only [Op.operands, List.mem_singleton] at hb; subst hb; exact (hK a ha).le hle
    · have hX' := (hX a ha).le hP k1 hle
      have den : Den D κ ι A P' r (nodeInl call str slot X (.set a ls s)) := by
        refine Den.op k1 k3 rfl rfl (fun _ => rfl) fun lam ρ hl => ?_
        rw [set_plain hD.tabs hw (get := ((P'.sem D.psets lam)[·]!)) (ok hl k1 _ hX'.lt)]
        simp only [nodeInl, Inl.eval, hX'.val lam ρ hl]; rfl
      rw [hx, den.iv, (hX a ha).iv]
      exact ⟨den, and_iff_left ivFits_none⟩
  | and a b | or a b =>
    rw [hn] at op h hv
    refine op (by simpa [Op.operands, RNode.kids] using hv) (by exact trivial) h
      (fun L _ hK => by simpa [Op.operands, RNode.kids] using hK) fun slot X _ hX _ => ?_
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at hX
    refine ⟨rfl, rfl, fun lam ρ hl => ?_, iff_true_intro ivFits_none⟩
    simp only [Op.run, nodeInl, Inl.eval, ← hX.1.val lam ρ hl, ← hX.2.val lam ρ hl, plain_isTrue]; rfl
  | bin o a b =>
    rw [hn] at op h hv
    refine op (by simpa [Op.operands, RNode.kids] using hv) (by exact trivial) h
      (fun L _ hK => by simpa [Op.operands, RNode.kids] using hK) fun slot X _ hX hx => ?_
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at hX
    refine ⟨?_, rfl, fun lam ρ hl => ?_, by rw [hx]⟩
    · cases o <;> simp only [Op.interval, nodeInl, Inl.iv, binIv, hX.1.iv, hX.2.iv, hX.1.lit, hX.2.lit] <;> rfl
    · simp only [Op.run, nodeInl, Inl.eval, ← hX.1.val lam ρ hl, ← hX.2.val lam ρ hl, plain_int]
      generalize ((P'.sem D.psets lam)[vals[a]!]!).int? = n
      generalize ((P'.sem D.psets lam)[vals[b]!]!).int? = m
      cases n <;> cases m <;> rfl
  | cmp o a b =>
    rw [hn] at op h hv
    have h1 : ∀ c ∈ (Op.cmp o vals[a]! vals[b]! (P.isU64 vals[a]! || P.isU64 vals[b]!)).operands, c < P.vals.size := by simpa [Op.operands, RNode.kids] using hv
    refine op h1 (by exact rfl) h
      (fun L _ hK => by simpa [Op.operands, RNode.kids] using hK) fun slot X _ hX _ => ?_
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at hX
    refine ⟨rfl, rfl, fun lam ρ hl => ?_, iff_true_intro ivFits_none⟩
    have hP' := (op_prog hP h1 (by exact rfl) h).1
    simp only [Op.run, nodeInl, Inl.eval, ← hX.1.val lam ρ hl, ← hX.2.val lam ρ hl,
      ← textEq_plain hD.tabs (ok hl hP' _ hX.1.lt) (ok hl hP' _ hX.2.lt)]
    generalize textEq (P'.sem D.psets lam)[vals[a]!]! (P'.sem D.psets lam)[vals[b]!]! = e
    cases e <;> rfl
  | range a lo hi' =>
    rw [hn] at op h hv
    refine op (by simpa [Op.operands, RNode.kids] using hv) (by exact rfl) h
      (fun L _ hK => by simpa [Op.operands, RNode.kids] using hK) fun slot X _ hX _ => ?_
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at hX
    refine ⟨rfl, rfl, fun lam ρ hl => ?_, iff_true_intro ivFits_none⟩
    simp only [Op.run, nodeInl, Inl.eval, ← hX.1.val lam ρ hl, ← hX.2.1.val lam ρ hl, ← hX.2.2.val lam ρ hl, plain_compare]; rfl
  | ite x a b =>
    rw [hn] at op h hv
    refine op (by simpa [Op.operands, RNode.kids] using hv) (by exact trivial) h
      (fun L _ hK => by simpa [Op.operands, RNode.kids] using hK) fun slot X _ hX hx => ?_
    simp only [RNode.kids, List.mem_cons, List.not_mem_nil, or_false, forall_eq_or_imp, forall_eq] at hX
    refine ⟨by simp only [Op.interval, nodeInl, Inl.iv, hX.2.1.iv, hX.2.2.iv]; rfl, rfl, fun lam ρ hl => ?_, by rw [hx]⟩
    simp only [Op.run, nodeInl, Inl.eval, ← hX.1.val lam ρ hl, ← hX.2.1.val lam ρ hl, ← hX.2.2.val lam ρ hl, plain_isTrue]
    split <;> rfl
  | dflt j d id =>
    rw [hn] at h hw
    simp only [nodeValue] at h
    cases hl : litValue D.strs P id d with
    | mk dv P1 =>
    rw [hl] at h
    -- The literal first.
    have lit : ProgOk D P1 ∧ P.Le P1 ∧ (∀ L, Within P1 L dv) ∧ Den D κ ι A P1 dv d.inl ∧
        (P1.unfit = none ↔ P.unfit = none ∧ d.Fits) := by
      cases d with
      | num d =>
        obtain ⟨g1, g2, g3, g4⟩ := num_prog hP hl
        refine ⟨g1, g2, fun L => ?_, Den.num g1 g3, by simpa [ELit.Fits] using g4⟩
        obtain ⟨w, h1, h2⟩ := g3
        exact .num (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
      | str s =>
        have hs' := hw.2 s rfl
        simp only [litValue, hs', Option.getD_some] at hl
        obtain ⟨g1, g2, g3, g4⟩ := str_prog hP hs' hl
        refine ⟨g1, g2, fun L => ?_, Den.str g1 hs' g3, by rw [g4]; simp [ELit.Fits]⟩
        obtain ⟨w, h1, h2⟩ := g3
        exact .str (lt_of_getElem? h1) (by rw [getElem!_of_getElem? h1]; exact h2)
    obtain ⟨g1, g2, g3, g4, g5⟩ := lit
    have hj := hs j hw.1
    obtain ⟨k1, k2, k3, k4⟩ := op_prog g1 (o := .dflt slots[j]! dv)
      (by simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false]; rintro a (rfl | rfl)
          · exact Nat.lt_of_lt_of_le hj g2.1
          · exact g4.lt) trivial h
    have hle := g2.trans k2
    unfold NodeOk NodeFits
    rw [hn]
    refine ⟨k1, hle, lt_of_getElem? k3.choose_spec.1, fun L hL _ => .of_op k3 ?_, _, by rw [k4, g5, and_assoc], fun slot X hS _ hx => ?_⟩
    · simp only [Op.operands, List.mem_cons, List.not_mem_nil, or_false]; rintro a (rfl | rfl)
      · exact (hL j hw.1).le hle
      · exact (g3 L).le k2
    · have hS := (hS j hw.1).le hP k1 hle
      have hd := g4.le g1 k1 k2
      have den : Den D κ ι A P' r (nodeInl call str slot X (.dflt j d id)) := by
        refine Den.op k1 k3 ?_ rfl hS.org fun lam ρ hl => ?_
        · simp only [Op.interval, nodeInl, Inl.iv, hS.iv, hd.iv, hull?]
          cases d <;> rfl
        · have e1 := hS.val lam ρ hl
          have e2 := hd.val lam ρ hl
          simp only [Op.run, nodeInl, Inl.eval, ← e1]
          generalize (P'.sem D.psets lam)[slots[j]!]! = v
          cases v <;> try rfl
          have e3 : Inl.eval ρ d.inl = d.val := by cases d <;> rfl
          exact e2.trans e3
      rw [hx]
      exact ⟨den, by rw [den.iv]⟩

/-! ## Where the characters of a value come from (rules.md §7.5) -/

/-- An operation that chooses between values chooses none with an argument's characters, but for the capture in `x ?? d`. -/
def Orgs (P : Prog) : Prop := ∀ v o, v < P.vals.size → P.vals[v]!.key = .op o →
  (∀ c a b, o = .ite c a b → P.vals[a]!.origin = none ∧ P.vals[b]!.origin = none) ∧ ∀ a d, o = .dflt a d → P.vals[d]!.origin = none

/-- What a value makes new in a program: nothing but itself. -/
theorem add_only {P P' : Prog} {v : VInfo} {r : Nat} (h : P.add v = (r, P')) :
    ∀ u, u < P'.vals.size → u < P.vals.size ∨ P'.vals[u]!.key = v.key := by
  unfold Prog.add at h
  split at h
  · cases h; exact fun _ hu => .inl hu
  · cases h
    intro u hu
    dsimp only at hu ⊢
    by_cases hlt : u < P.vals.size
    · exact .inl hlt
    · have : u = P.vals.size := by simp at hu; omega
      subst this; rw [getElem!_push_eq]; exact .inr rfl

theorem op_only {sets : Array PSet} {P P' : Prog} {o : Op} {r : Nat} (h : P.op sets o = (r, P')) :
    ∀ u, u < P'.vals.size → u < P.vals.size ∨ P'.vals[u]!.key = .op o := by
  cases hi : P.ids[Key.op o]? with
  | some i =>
    unfold Prog.op at h
    rw [Std.HashMap.get?_eq_getElem?, hi] at h
    cases h; exact fun _ hu => .inl hu
  | none =>
    rw [Prog.op_new hi] at h
    split at h
    · split at h
      · exact add_only h
      · exact add_only (P := { P with unfit := some "an integer expression may not fit 64 bits" }) h
    · exact add_only h

theorem num_only {P P' : Prog} {d : Dec} {free : Bool} {r : Nat} (h : P.num d free = (r, P')) :
    ∀ u, u < P'.vals.size → u < P.vals.size ∨ P'.vals[u]!.key = .num d.dnum := by
  unfold Prog.num at h
  dsimp only at h
  split at h
  · exact add_only h
  · exact add_only (P := { P with unfit := some "a number literal that doesn't fit 64 bits" }) h

theorem Orgs.grow {P P' : Prog} (hP : ProgOk D P) (hl : P.Le P') (h : Orgs P)
    (hn : ∀ u o, u < P'.vals.size → ¬ u < P.vals.size → P'.vals[u]!.key = .op o →
      (∀ c a b, o = .ite c a b → P'.vals[a]!.origin = none ∧ P'.vals[b]!.origin = none) ∧ ∀ a d, o = .dflt a d → P'.vals[d]!.origin = none) :
    Orgs P' := by
  intro v o hv ho
  by_cases hlt : v < P.vals.size
  · rw [hl.get hlt] at ho
    have hk := hP.operand hlt ho
    obtain ⟨h1, h2⟩ := h v o hlt ho
    refine ⟨fun c a b he => ?_, fun a d he => ?_⟩
    · subst he
      rw [hl.get (Nat.lt_trans (hk a (by simp [Op.operands])) hlt), hl.get (Nat.lt_trans (hk b (by simp [Op.operands])) hlt)]
      exact h1 c a b rfl
    · subst he
      rw [hl.get (Nat.lt_trans (hk d (by simp [Op.operands])) hlt)]
      exact h2 a d rfl
  · exact hn v o hv hlt ho

theorem nodeValue_orgs {P P' : Prog} {slots vals : Array Nat} {free : Bool} {n : RNode} {r : Nat} (hP : ProgOk D P) (hP' : ProgOk D P')
    (hl : P.Le P') (ho : Orgs P) (hite : ∀ c a b, n = .ite c a b → vals[a]! < P.vals.size ∧ vals[b]! < P.vals.size ∧ P.vals[vals[a]!]!.origin = none ∧ P.vals[vals[b]!]!.origin = none)
    (h : nodeValue D.psets D.strs P slots vals free n = (r, P')) : Orgs P' := by
  have plain : ∀ {o : Op}, P.op D.psets o = (r, P') → (∀ c a b, o ≠ .ite c a b) → (∀ a d, o ≠ .dflt a d) → Orgs P' := by
    intro o h h1 h2
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    rcases op_only h u hu with h3 | h3
    · exact absurd h3 hn
    · rw [h3] at hk; cases hk
      exact ⟨fun c a b he => absurd he (h1 c a b), fun a d he => absurd he (h2 a d)⟩
  cases n with
  | num d =>
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    rcases num_only h u hu with h3 | h3
    · exact absurd h3 hn
    · rw [h3] at hk; cases hk
  | str id =>
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    rcases add_only h u hu with h3 | h3
    · exact absurd h3 hn
    · rw [h3] at hk; cases hk
  | slot _ | name _ | paren _ | call _ _ => cases h; exact ho
  | set a ls s =>
    simp only [nodeValue] at h
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    rcases op_only h u hu with h3 | h3
    · rw [(checkSet_same P vals[a]! D.psets[s]?).1] at h3; exact absurd h3 hn
    · rw [h3] at hk; cases hk
      exact ⟨fun _ _ _ he => (by cases he), fun _ _ he => (by cases he)⟩
  | ite c a b =>
    obtain ⟨h1, h2, h3, h4⟩ := hite c a b rfl
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    rcases op_only h u hu with h5 | h5
    · exact absurd h5 hn
    · rw [h5] at hk; cases hk
      refine ⟨fun c' a' b' he => ?_, fun _ _ he => by cases he⟩
      cases he
      rw [hl.get h1, hl.get h2]; exact ⟨h3, h4⟩
  | dflt i d id =>
    simp only [nodeValue] at h
    refine ho.grow hP hl fun u o' hu hn hk => ?_
    -- The default is a literal.
    have key : ∀ {dv : Nat} {P1 : Prog}, (∀ u, u < P1.vals.size → u < P.vals.size ∨ ∀ o, P1.vals[u]!.key ≠ .op o) →
        P1.op D.psets (.dflt slots[i]! dv) = (r, P') → P1.Le P' → (∃ w, P1.vals[dv]? = some w ∧ ((∃ x, w.key = .num x) ∨ ∃ x, w.key = .str x)) →
        (∀ c a b, o' = .ite c a b → P'.vals[a]!.origin = none ∧ P'.vals[b]!.origin = none) ∧ ∀ a d, o' = .dflt a d → P'.vals[d]!.origin = none := by
      intro dv P1 h1 h2 h3 ⟨w, h4, h5⟩
      rcases op_only h2 u hu with h6 | h6
      · rw [h3.get h6] at hk
        rcases h1 u h6 with h7 | h7
        · exact absurd h7 hn
        · exact absurd hk (h7 _)
      · rw [h6] at hk; cases hk
        refine ⟨fun _ _ _ he => (by cases he), fun a d he => ?_⟩
        cases he
        have h7 := h3.2 _ _ h4
        have h8 := hP'.info _ _ h7
        rw [getElem!_of_getElem? h7]
        unfold InfoOk at h8
        rcases h5 with ⟨x, h5⟩ | ⟨x, h5⟩ <;> rw [h5] at h8
        · exact h8.2.2
        · exact h8.2.1
    -- An operation is made of values that are there, so the program with the literal is one of those before.
    have opLe : ∀ {P1 : Prog} {o : Op}, P1.op D.psets o = (r, P') → P1.Le P' := by
      intro P1 o h
      cases hi : P1.ids[Key.op o]? with
      | some i =>
        unfold Prog.op at h
        rw [Std.HashMap.get?_eq_getElem?, hi] at h
        cases h; exact .refl _
      | none =>
        have add : ∀ {P2 : Prog} {v : VInfo}, P2.vals = P1.vals → P2.add v = (r, P') → P1.Le P' := by
          intro P2 v e h
          unfold Prog.add at h
          split at h
          · cases h; unfold Prog.Le; rw [e]; exact ⟨Nat.le_refl _, fun _ _ h => h⟩
          · cases h; unfold Prog.Le; dsimp only; rw [e]; exact ⟨by simp, fun i w hw => getElem?_push_some hw⟩
        rw [Prog.op_new hi] at h
        split at h
        · split at h
          · exact add rfl h
          · exact add (P2 := { P1 with unfit := some "an integer expression may not fit 64 bits" }) rfl h
        · exact add rfl h
    have found : ∀ {P1 P2 : Prog} {v : VInfo} {dv : Nat}, P2.vals = P.vals → P2.ids = P.ids → P2.add v = (dv, P1) → ∃ w, P1.vals[dv]? = some w ∧ w.key = v.key := by
      intro P1 P2 v dv e1 e2 h
      unfold Prog.add at h
      rw [Std.HashMap.get?_eq_getElem?, e2] at h
      split at h
      · next i hi =>
        cases h
        obtain ⟨w, a, b⟩ := (hP.ids _ _).mp hi
        exact ⟨w, by rw [e1]; exact a, b⟩
      · cases h; exact ⟨v, by simp, rfl⟩
    cases d with
    | num d =>
      cases hl' : P.num d false with
      | mk dv P1 =>
      simp only [litValue, hl'] at h
      refine key (fun u hu => (num_only hl' u hu).imp (fun h => h) fun h o => by rw [h]; simp) h (opLe h) ?_
      have : ∃ w, P1.vals[dv]? = some w ∧ w.key = .num d.dnum := by
        unfold Prog.num at hl'
        dsimp only at hl'
        split at hl'
        · exact found rfl rfl hl'
        · exact found (P2 := { P with unfit := some "a number literal that doesn't fit 64 bits" }) rfl rfl hl'
      obtain ⟨w, a, b⟩ := this
      exact ⟨w, a, .inl ⟨_, b⟩⟩
    | str s =>
      cases hl' : P.str id (D.strs[id]?.getD default) with
      | mk dv P1 =>
      simp only [litValue, hl'] at h
      refine key (fun u hu => (add_only hl' u hu).imp (fun h => h) fun h o => by rw [h]; simp) h (opLe h) ?_
      obtain ⟨w, a, b⟩ := found rfl rfl hl'
      exact ⟨w, a, .inr ⟨_, b⟩⟩
  | _ => exact plain h (fun _ _ _ he => by cases he) fun _ _ he => by cases he

/-- A condition makes no arguments. -/
theorem nodeValue_args {psets : Array PSet} {strs : Array (String × Nat)} {P P' : Prog} {slots vals : Array Nat} {free : Bool} {n : RNode} {r : Nat}
    (hl : P.Le P') (h : nodeValue psets strs P slots vals free n = (r, P')) : ∀ (v i : Nat), v < P'.vals.size → P'.vals[v]!.key = .arg i → v < P.vals.size := by
  have old : ∀ {k : Key}, (∀ i, k ≠ .arg i) → (∀ u, u < P'.vals.size → u < P.vals.size ∨ P'.vals[u]!.key = k) →
      ∀ (v i : Nat), v < P'.vals.size → P'.vals[v]!.key = .arg i → v < P.vals.size := by
    intro k hk h v i hv hi
    rcases h v hv with h1 | h1
    · exact h1
    · rw [h1] at hi; exact absurd hi (hk i)
  cases n with
  | num d => exact old (by simp) (num_only h)
  | str id => exact old (by simp) (add_only h)
  | slot _ | name _ | paren _ | call _ _ => cases h; exact fun v _ hv _ => hv
  | set a ls s =>
    simp only [nodeValue] at h
    have := op_only h
    rw [(checkSet_same P vals[a]! psets[s]?).1] at this
    exact old (by simp) this
  | dflt i d id =>
    simp only [nodeValue] at h
    intro v j hv hj
    have key : ∀ {dv : Nat} {P1 : Prog}, (∀ u, u < P1.vals.size → u < P.vals.size ∨ ∀ i, P1.vals[u]!.key ≠ .arg i) → P1.vals.size ≤ P'.vals.size →
        (∀ u, u < P1.vals.size → P'.vals[u]! = P1.vals[u]!) → P1.op psets (.dflt slots[i]! dv) = (r, P') → v < P.vals.size := by
      intro dv P1 h1 _ h3 h2
      rcases op_only h2 v hv with h6 | h6
      · rcases h1 v h6 with h7 | h7
        · exact h7
        · rw [h3 v h6] at hj; exact absurd hj (h7 _)
      · rw [h6] at hj; cases hj
    have opSame : ∀ {P1 : Prog} {o : Op}, P1.op psets o = (r, P') → P1.vals.size ≤ P'.vals.size ∧ ∀ u, u < P1.vals.size → P'.vals[u]! = P1.vals[u]! := by
      intro P1 o h
      cases hi : P1.ids[Key.op o]? with
      | some i =>
        unfold Prog.op at h
        rw [Std.HashMap.get?_eq_getElem?, hi] at h
        cases h; exact ⟨Nat.le_refl _, fun _ _ => rfl⟩
      | none =>
        have add : ∀ {P2 : Prog} {v : VInfo}, P2.vals = P1.vals → P2.add v = (r, P') → P1.vals.size ≤ P'.vals.size ∧ ∀ u, u < P1.vals.size → P'.vals[u]! = P1.vals[u]! := by
          intro P2 v e h
          unfold Prog.add at h
          split at h
          · cases h; rw [e]; exact ⟨Nat.le_refl _, fun _ _ => rfl⟩
          · cases h; dsimp only; rw [e]; exact ⟨by simp, fun u hu => getElem!_push_lt hu⟩
        rw [Prog.op_new hi] at h
        split at h
        · split at h
          · exact add rfl h
          · exact add (P2 := { P1 with unfit := some "an integer expression may not fit 64 bits" }) rfl h
        · exact add rfl h
    cases d with
    | num d =>
      cases hl' : P.num d false with
      | mk dv P1 =>
      simp only [litValue, hl'] at h
      exact key (fun u hu => (num_only hl' u hu).imp (fun h => h) fun h o => by rw [h]; simp) (opSame h).1 (opSame h).2 h
    | str s =>
      cases hl' : P.str id (strs[id]?.getD default) with
      | mk dv P1 =>
      simp only [litValue, hl'] at h
      exact key (fun u hu => (add_only hl' u hu).imp (fun h => h) fun h o => by rw [h]; simp) (opSame h).1 (opSame h).2 h
  | _ => exact old (by simp) (op_only h)

/-! ## The loop -/

variable {may : String → Bool} {call : Nat → List Inl → Inl} {str : Nat → String}

/--
A frame of `valueLoop`: the nodes compiled so far are what they mean,
whatever expressions stand for its slots, and the check has found nothing
only if every one of them passes it. `Goal` says that the condition at the
bottom passes the check: then so does the body here, for the arguments that
led to it.
-/
structure VFrameOk (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P : Prog) (Goal : Prop) (nf ns : Nat) (slotsK : Array Slot) (ks : Array Kind)
    (fr : VFrame) : Prop where
  wf : BodyWF D nf ns fr.body
  kinded : KindedTo D slotsK fr.body ks fr.free fr.body.size
  le : fr.at_ ≤ fr.body.size
  vsize : fr.vals.size = fr.at_
  slots : ∀ j, j < ns → fr.slots[j]! < P.vals.size
  vals : ∀ i, i < fr.at_ → fr.vals[i]! < P.vals.size
  den : ∀ slot, SlotsAre κ may slotsK slot ns → (∀ j, j < ns → Den D κ ι A P fr.slots[j]! (slot j)) → ∀ i, i < fr.at_ →
    Den D κ ι A P fr.vals[i]! (bodyInl call str slot fr.body)[i]! ∧
      (P.unfit = none → NodeFits κ ι D call str (bodyInl call str slot fr.body) fr.body fr.free i)
  within : ∀ L : Key → Prop, (∀ j, j < ns → Within P L fr.slots[j]!) → ∀ i, i < fr.at_ → Within P L fr.vals[i]!
  ghost : ∃ slot, SlotsAre κ may slotsK slot ns ∧ (∀ j, j < ns → Den D κ ι A P fr.slots[j]! (slot j)) ∧
    (Goal → (rootInl call str slot fr.body).Fits κ ι)

/-- A program that has grown is no less checked. -/
structure Grown (D : FileSt) (P P' : Prog) : Prop where
  old : ProgOk D P
  new : ProgOk D P'
  le : P.Le P'
  unfit : P'.unfit = none → P.unfit = none
  orgs : Orgs P → Orgs P'
  args : ∀ (v i : Nat), v < P'.vals.size → P'.vals[v]!.key = .arg i → v < P.vals.size

theorem Grown.refl {P : Prog} (h : ProgOk D P) : Grown D P P := ⟨h, h, .refl _, id, id, fun _ _ hv _ => hv⟩
theorem Grown.trans {P Q R : Prog} (h : Grown D P Q) (h' : Grown D Q R) : Grown D P R :=
  ⟨h.old, h'.new, h.le.trans h'.le, fun hu => h.unfit (h'.unfit hu), fun ho => h'.orgs (h.orgs ho), fun v i hv hk => by
    have h1 := h'.args v i hv hk
    rw [h'.le.get h1] at hk; exact h.args v i h1 hk⟩

theorem VFrameOk.grow {P P' : Prog} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind} {fr : VFrame}
    (g : Grown D P P') (h : VFrameOk κ may ι A D call str P Goal nf ns slotsK ks fr) :
    VFrameOk κ may ι A D call str P' Goal nf ns slotsK ks fr := by
  refine ⟨h.wf, h.kinded, h.le, h.vsize, fun j hj => Nat.lt_of_lt_of_le (h.slots j hj) g.le.1,
    fun i hi => Nat.lt_of_lt_of_le (h.vals i hi) g.le.1, fun slot hS hd i hi => ?_, fun L hL i hi => ?_, ?_⟩
  · obtain ⟨h1, h2⟩ := h.den slot hS (fun j hj => (hd j hj).back g.old g.new g.le (h.slots j hj)) i hi
    exact ⟨h1.le g.old g.new g.le, fun hu => h2 (g.unfit hu)⟩
  · exact (h.within L (fun j hj => (hL j hj).back g.old g.le (h.slots j hj)) i hi).le g.le
  · obtain ⟨slot, h1, h2, h3⟩ := h.ghost
    exact ⟨slot, h1, fun j hj => (h2 j hj).le g.old g.new g.le, h3⟩

/-- A call that has been compiled: its value is the body with the arguments' expressions for the parameters. -/
def CallOk (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P : Prog) (f : Nat) (args : Array Nat) (r : Nat) : Prop :=
  ∃ F ps k, D.fns[f]? = some F ∧ F.kinds = some (ps, k) ∧ args.size = F.arity ∧ (∀ j, j < F.arity → args[j]! < P.vals.size) ∧
    r < P.vals.size ∧
    (∀ slot, SlotsAre κ may (kindSlots ps) slot F.arity → (∀ j, j < F.arity → Den D κ ι A P args[j]! (slot j)) →
      Den D κ ι A P r (rootInl call str slot F.body) ∧
      (P.unfit = none → (∀ j, j < F.arity → (slot j).Fits κ ι) → (rootInl call str slot F.body).Fits κ ι)) ∧
    ∀ L : Key → Prop, (∀ j, j < F.arity → Within P L args[j]!) → Within P L r

theorem CallOk.grow {P P' : Prog} {f r : Nat} {args : Array Nat} (g : Grown D P P') (h : CallOk κ may ι A D call str P f args r) :
    CallOk κ may ι A D call str P' f args r := by
  obtain ⟨F, ps, k, h1, h2, h3, h4, h5, h6, h7⟩ := h
  refine ⟨F, ps, k, h1, h2, h3, fun j hj => Nat.lt_of_lt_of_le (h4 j hj) g.le.1, Nat.lt_of_lt_of_le h5 g.le.1, fun slot hS hd => ?_,
    fun L hL => (h7 L fun j hj => (hL j hj).back g.old g.le (h4 j hj)).le g.le⟩
  obtain ⟨a, b⟩ := h6 slot hS fun j hj => (hd j hj).back g.old g.new g.le (h4 j hj)
  exact ⟨a.le g.old g.new g.le, fun hu => b (g.unfit hu)⟩

def CallsOk (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P : Prog) (calls : Calls) : Prop :=
  ∀ (f : Nat) (args : Array Nat) r, calls[(f, args)]? = some r → CallOk κ may ι A D call str P f args r

theorem CallsOk.grow {P P' : Prog} {calls : Calls} (g : Grown D P P') (h : CallsOk κ may ι A D call str P calls) :
    CallsOk κ may ι A D call str P' calls := fun f args r hr => (h f args r hr).grow g

/-- The frames of `valueLoop`: the condition at the bottom, and calls. -/
inductive VFrames (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P : Prog) (Goal : Prop) (nf ns : Nat) (slotsK : Array Slot) (ks : Array Kind)
    (body : Array RNode) (slots : Array Nat) (free : Array Bool) : List VFrame → Prop
  | top {fr : VFrame} : fr.call = none → fr.body = body → fr.slots = slots → fr.free = free →
      VFrameOk κ may ι A D call str P Goal nf ns slotsK ks fr → VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free [fr]
  | call {fr : VFrame} {rest : List VFrame} {f : Nat} {args : Array Nat} {F : Fn} {ps ks' : Array Kind} {k : Kind} :
      fr.call = some (f, args) → D.fns[f]? = some F → F.kinds = some (ps, k) → args.size = F.arity → fr.body = F.body → fr.slots = args →
      VFrameOk κ may ι A D call str P Goal f F.arity (kindSlots ps) ks' fr →
      VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free rest →
      VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free (fr :: rest)

theorem VFrames.grow {P P' : Prog} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind} {body : Array RNode}
    {slots : Array Nat} {free : Array Bool} {frs : List VFrame} (g : Grown D P P')
    (h : VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free frs) :
    VFrames κ may ι A D call str P' Goal nf ns slotsK ks body slots free frs := by
  induction h with
  | top a b c d e => exact .top a b c d (e.grow g)
  | call a b c d e f h _ ih => exact .call a b c d e f (h.grow g) ih

/-- The frame on top: what it is, whichever it is, and that it may go on. -/
theorem VFrames.head {P : Prog} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind} {body : Array RNode}
    {slots : Array Nat} {free : Array Bool} {fr : VFrame} {rest : List VFrame}
    (h : VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free (fr :: rest)) :
    ∃ nf' ns' slotsK' ks', VFrameOk κ may ι A D call str P Goal nf' ns' slotsK' ks' fr ∧
      ∀ {P' : Prog} {fr' : VFrame}, Grown D P P' → fr'.call = fr.call → fr'.body = fr.body → fr'.slots = fr.slots → fr'.free = fr.free →
        VFrameOk κ may ι A D call str P' Goal nf' ns' slotsK' ks' fr' →
        VFrames κ may ι A D call str P' Goal nf ns slotsK ks body slots free (fr' :: rest) := by
  cases h with
  | top a b c d e =>
    exact ⟨_, _, _, _, e, fun g h1 h2 h3 h4 h5 => .top (h1.trans a) (h2.trans b) (h3.trans c) (h4.trans d) h5⟩
  | call a b c d e f h i =>
    exact ⟨_, _, _, _, h, fun g h1 h2 h3 h4 h5 => .call (h1.trans a) b c d (h2.trans e) (h3.trans f) h5 (i.grow g)⟩

/-- What the loop gives: the value of the condition at the bottom. -/
structure Compiles (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (A : (Key → V) → (String → V) → Prop) (D : FileSt)
    (call : Nat → List Inl → Inl) (str : Nat → String) (P : Prog) (Goal : Prop) (ns : Nat) (slotsK : Array Slot)
    (body : Array RNode) (slots : Array Nat) (r : Nat) (P' : Prog) (calls' : Calls) : Prop where
  grown : Grown D P P'
  calls : CallsOk κ may ι A D call str P' calls'
  dead : P'.unfit ≠ none → ¬ Goal
  lt : r < P'.vals.size
  den : ∀ slot, SlotsAre κ may slotsK slot ns → (∀ j, j < ns → Den D κ ι A P' slots[j]! (slot j)) →
    Den D κ ι A P' r (rootInl call str slot body) ∧
      (P'.unfit = none → (∀ j, j < ns → (slot j).Fits κ ι) → (rootInl call str slot body).Fits κ ι)
  within : ∀ L : Key → Prop, (∀ j, j < ns → Within P' L slots[j]!) → Within P' L r

/-- A frame that is done gives its body. -/
theorem VFrameOk.done {P : Prog} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind} {fr : VFrame} (hD : FileOk D)
    (S : Sem D call str) (h : VFrameOk κ may ι A D call str P Goal nf ns slotsK ks fr) (he : fr.at_ = fr.body.size) :
    fr.vals.back! < P.vals.size ∧
    (∀ slot, SlotsAre κ may slotsK slot ns → (∀ j, j < ns → Den D κ ι A P fr.slots[j]! (slot j)) →
      Den D κ ι A P fr.vals.back! (rootInl call str slot fr.body) ∧
      (P.unfit = none → (∀ j, j < ns → (slot j).Fits κ ι) → (rootInl call str slot fr.body).Fits κ ι)) ∧
    ∀ L : Key → Prop, (∀ j, j < ns → Within P L fr.slots[j]!) → Within P L fr.vals.back! := by
  have hp := h.wf.tree.pos
  have hb : fr.vals.back! = fr.vals[fr.body.size - 1]! := by rw [back!_eq, h.vsize, he]
  rw [hb]
  refine ⟨h.vals _ (by omega), fun slot hS hd => ?_, fun L hL => h.within L hL _ (by omega)⟩
  refine ⟨(h.den slot hS hd _ (by omega)).1, fun hu hf => ?_⟩
  exact Checked.up ⟨hD, S, h.wf, h.kinded, hS⟩ hf fun i hi => (h.den slot hS hd i (by omega)).2 hu

/-- A frame goes one node on, its value found. -/
theorem VFrameOk.step {P P' : Prog} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind} {fr : VFrame} {r : Nat}
    (g : Grown D P P') (h : VFrameOk κ may ι A D call str P Goal nf ns slotsK ks fr) (hlt : fr.at_ < fr.body.size) (hr : r < P'.vals.size)
    (hd : ∀ slot, SlotsAre κ may slotsK slot ns → (∀ j, j < ns → Den D κ ι A P' fr.slots[j]! (slot j)) →
      Den D κ ι A P' r (bodyInl call str slot fr.body)[fr.at_]! ∧
        (P'.unfit = none → NodeFits κ ι D call str (bodyInl call str slot fr.body) fr.body fr.free fr.at_))
    (hw : ∀ L : Key → Prop, (∀ j, j < ns → Within P' L fr.slots[j]!) → Within P' L r) :
    VFrameOk κ may ι A D call str P' Goal nf ns slotsK ks (fr.next r) := by
  have h' := h.grow g
  have new : ∀ i, i < fr.at_ + 1 → i < fr.at_ ∨ i = fr.at_ := fun i hi => by omega
  have get : ∀ i, i < fr.at_ → (fr.vals.push r)[i]! = fr.vals[i]! := fun i hi => getElem!_push_lt (by rw [h.vsize]; exact hi)
  have last : (fr.vals.push r)[fr.at_]! = r := by rw [← h.vsize]; exact getElem!_push_eq
  refine ⟨h.wf, h.kinded, hlt, by simp [VFrame.next, h.vsize], h'.slots, fun i hi => ?_, fun slot hS hds i hi => ?_, fun L hL i hi => ?_, h'.ghost⟩
  · show (fr.vals.push r)[i]! < _
    rcases new i hi with hi | rfl
    · rw [get i hi]; exact h'.vals i hi
    · rw [last]; exact hr
  · show Den D κ ι A P' (fr.vals.push r)[i]! _ ∧ _
    rcases new i hi with hi | rfl
    · rw [get i hi]; exact h'.den slot hS hds i hi
    · rw [last]; exact hd slot hS hds
  · show Within P' L (fr.vals.push r)[i]!
    rcases new i hi with hi | rfl
    · rw [get i hi]; exact h'.within L hL i hi
    · rw [last]; exact hw L hL

theorem valueLoop_ok {unit off : Nat} {counted : Bool} {Goal : Prop} {nf ns : Nat} {slotsK : Array Slot} {ks : Array Kind}
    {body : Array RNode} {slots : Array Nat} {free : Array Bool} (hD : FileOk D) (S : Sem D call str)
    (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k)) : ∀ (m : Nat) {frs : List VFrame} {P P' : Prog} {calls calls' : Calls} {r : Nat}
    {t t' : LoadSt FileSt}, t.data = D → ProgOk D P → CallsOk κ may ι A D call str P calls → (P.unfit ≠ none → ¬ Goal) →
    VFrames κ may ι A D call str P Goal nf ns slotsK ks body slots free frs →
    valueLoop unit off counted m frs P calls t = .ok (r, P', calls') t' →
    t'.data = D ∧ Compiles κ may ι A D call str P Goal ns slotsK body slots r P' calls' := by
  intro m
  induction m with
  | zero => intro frs P P' calls calls' r t t' _ _ _ _ _ h; unfold valueLoop at h; cases h
  | succ m ih =>
    intro frs P P' calls calls' r t t' ht hP hC hG hfr h
    cases frs with
    | nil => cases hfr
    | cons fr rest =>
      unfold valueLoop at h
      obtain ⟨_, t1, h1, h2⟩ := bind_ok h
      clear h
      have e1 := (tick_ok h1).trans ht
      clear h1 ht t
      obtain ⟨nf', ns', slotsK', ks', hh, hgo⟩ := hfr.head
      split at h2
      · next hlt =>
        have hn : fr.body[fr.at_]! = fr.body[fr.at_] := by simp [hlt]
        rw [← hn] at h2
        have hw := hh.wf.node fr.at_ hlt
        obtain ⟨d, t2, h3, h4⟩ := bind_ok h2
        obtain ⟨rfl, rfl⟩ := get_ok h3
        clear h2 h3
        dsimp only at h4
        have kids := hh.wf.tree.kids fr.at_ hlt
        cases hc : fr.body[fr.at_]!.call? with
        | none =>
          rw [hc] at h4
          dsimp only at h4
          rw [e1] at h4
          cases hv : nodeValue D.psets D.strs P fr.slots fr.vals fr.free[fr.at_]! fr.body[fr.at_]! with
          | mk r1 P1 =>
          rw [hv] at h4
          obtain ⟨g1, g2, g3, g4, ok, g5, g6⟩ := nodeValue_ok (κ := κ) (ι := ι) (A := A) hD S hA hP hw hc hh.slots
            (fun a ha => hh.vals a (kids a ha).1) hv
          have g : Grown D P P1 := by
            refine ⟨hP, g1, g2, fun hu => (g5.mp hu).1, fun ho => nodeValue_orgs hP g1 g2 ho (fun c a b hn => ?_) hv, nodeValue_args g2 hv⟩
            obtain ⟨slot, k1, k2, _⟩ := hh.ghost
            obtain ⟨_, fs, k3, _⟩ := hh.kinded.node fr.at_ hlt
            have ka : a ∈ fr.body[fr.at_]!.kids := by rw [hn]; simp [RNode.kids]
            have kb : b ∈ fr.body[fr.at_]!.kids := by rw [hn]; simp [RNode.kids]
            have ha := (kinded_inl hD S nf' hh.wf hh.kinded k1 a (by have := (kids a ka).1; omega)).1
            have hb := (kinded_inl hD S nf' hh.wf hh.kinded k1 b (by have := (kids b kb).1; omega)).1
            rw [hn] at k3
            simp only [nodeKind] at k3
            split at k3
            · cases k3
            · obtain ⟨k4, _, _⟩ := given_ok k3
              simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at k4
              refine ⟨hh.vals a (kids a ka).1, hh.vals b (kids b kb).1, (hh.den slot k1 k2 a (kids a ka).1).1.org ?_, (hh.den slot k1 k2 b (kids b kb).1).1.org ?_⟩
              · rw [ha]; exact k4.2
              · rw [hb, ← k4.1]; exact k4.2
          have node : ∀ slot, SlotsAre κ may slotsK' slot ns' → (∀ j, j < ns' → Den D κ ι A P fr.slots[j]! (slot j)) →
              Den D κ ι A P1 r1 (bodyInl call str slot fr.body)[fr.at_]! ∧
              (ok ↔ NodeFits κ ι D call str (bodyInl call str slot fr.body) fr.body fr.free fr.at_) :=
            fun slot hS hd => g6 slot _ hd (fun a ha => (hh.den slot hS hd a (kids a ha).1).1) (bodyInl_node hh.wf.tree hlt)
          have dead : P1.unfit ≠ none → ¬ Goal := by
            intro hu hgoal
            by_cases hu0 : P.unfit = none
            · obtain ⟨slot, k1, k2, k3⟩ := hh.ghost
              have k4 := Checked.nodes ⟨hD, S, hh.wf, hh.kinded, k1⟩ (k3 hgoal) fr.at_ hlt
              exact hu (g5.mpr ⟨hu0, (node slot k1 k2).2.mpr k4⟩)
            · exact hG hu0 hgoal
          have hstep := hh.step g hlt g3 (fun slot hS hd => by
            obtain ⟨k1, k2⟩ := node slot hS fun j hj => (hd j hj).back hP g1 g2 (hh.slots j hj)
            exact ⟨k1, fun hu => k2.mp (g5.mp hu).2⟩)
            (fun L hL => g4 L (fun j hj => (hL j hj).back hP g2 (hh.slots j hj))
              (fun a ha => hh.within L (fun j hj => (hL j hj).back hP g2 (hh.slots j hj)) a (kids a ha).1))
          obtain ⟨r0, r1, r2, r3, r4, r5, r6⟩ := ih e1 g1 (hC.grow g) dead (hgo (fr' := fr.next r1) g rfl rfl rfl rfl hstep) h4
          exact ⟨r0, g.trans r1, r2, r3, r4, r5, r6⟩
        | some fa =>
          obtain ⟨f, as⟩ := fa
          have hcall := call?_some hc
          rw [hc] at h4
          dsimp only at h4
          rw [hcall] at hw
          obtain ⟨hfl, F, hF, hsz⟩ := hw
          -- The kinds of the call's arguments are those the function has.
          obtain ⟨kr, fs, _, _, hk3⟩ := hh.kinded.node fr.at_ hlt
          obtain ⟨F', hF', hkF⟩ := hk3 f as hcall
          rw [hF] at hF'; cases hF'
          have hkid : ∀ (j : Nat) (hj : j < as.size), as[j] < fr.at_ ∧ fr.body[as[j]]!.isName = false := fun j hj =>
            kids _ (by rw [hcall]; simp [RNode.kids])
          have hargs : ∀ (j : Nat) (hj : j < as.size), (as.map fun a => fr.vals[a]!)[j]! = fr.vals[as[j]]! := by
            intro j hj; simp [hj]
          -- What stands for the parameters, in the caller's terms.
          have args : ∀ slot, SlotsAre κ may slotsK' slot ns' → (∀ j, j < ns' → Den D κ ι A P fr.slots[j]! (slot j)) →
              SlotsAre κ may (kindSlots (as.map (ks'[·]!))) ((as.toList.map ((bodyInl call str slot fr.body)[·]!)).getD · default) F.arity ∧
              ∀ j, j < F.arity → Den D κ ι A P (as.map fun a => fr.vals[a]!)[j]! ((as.toList.map ((bodyInl call str slot fr.body)[·]!)).getD j default) := by
            intro slot hS hd
            have e2 : ∀ (j : Nat) (hj : j < as.size), (as.toList.map ((bodyInl call str slot fr.body)[·]!)).getD j default = (bodyInl call str slot fr.body)[as[j]]! := by
              intro j hj; simp [List.getD, hj]
            refine ⟨fun j hj => ?_, fun j hj => ?_⟩
            · have hj' : j < as.size := by omega
              have e3 : (kindSlots (as.map (ks'[·]!)))[j]! = { name := "", kind := ks'[as[j]]! } := by simp [kindSlots, hj']
              obtain ⟨k1, k2⟩ := kinded_inl hD S nf' hh.wf hh.kinded hS as[j] (by have := (hkid j hj').1; omega)
              simp only [e2 j hj', e3]
              exact ⟨k1, fun h => (by cases h), fun _ => k2 (hkid j hj').2⟩
            · have hj' : j < as.size := by omega
              rw [hargs j hj', e2 j hj']
              exact (hh.den slot hS hd _ (hkid j hj').1).1
          obtain ⟨_, t3, h5, h6⟩ := bind_ok h4
          have e3 := (tick_ok h5).trans e1
          clear h4 h5
          obtain ⟨argv, hargv⟩ : ∃ argv, argv = as.map fun a => fr.vals[a]! := ⟨_, rfl⟩
          rw [← hargv] at h6
          have hsize : argv.size = F.arity := by rw [hargv]; simpa using hsz
          have hlta : ∀ j, j < F.arity → argv[j]! < P.vals.size := fun j hj => by
            rw [hargv, hargs j (by omega)]; exact hh.vals _ (hkid j (by omega)).1
          rw [Std.HashMap.get?_eq_getElem?] at h6
          cases hcs : calls[(f, argv)]? with
          | some r1 =>
            rw [hcs] at h6
            obtain ⟨F', ps, k, c1, c2, c3, c4, c5, c6, c7⟩ := hC f argv r1 hcs
            rw [hF] at c1; cases c1
            rw [hkF] at c2; cases c2
            have hstep := hh.step (.refl hP) hlt c5 (fun slot hS hd => by
              obtain ⟨a1, a2⟩ := args slot hS hd
              obtain ⟨b1, b2⟩ := c6 _ a1 (by rw [hargv]; exact a2)
              refine ⟨?_, fun hu => ?_⟩
              · rw [bodyInl_node hh.wf.tree hlt, hcall]
                simp only [nodeInl, S.call f F hF]
                exact b1.callInl _
              · unfold NodeFits
                rw [hcall]
                intro F' hF' hfit
                rw [hF] at hF'; cases hF'
                refine b2 hu fun j hj => ?_
                have : (as.toList.map ((bodyInl call str slot fr.body)[·]!)).getD j default = (bodyInl call str slot fr.body)[as[j]'(by omega)]! := by
                  simp [List.getD, show j < as.size by omega]
                rw [this]; exact hfit _ (by simp))
              (fun L hL => c7 L fun j hj => by
                rw [hargv, hargs j (by omega)]; exact hh.within L hL _ (hkid j (by omega)).1)
            exact ih e3 hP hC hG (hgo (fr' := fr.next r1) (.refl hP) rfl rfl rfl rfl hstep) h6
          | none =>
            rw [hcs] at h6
            dsimp only at h6
            have hFb : t2.data.fns[f]! = F := by rw [e1]; exact getElem!_of_getElem? hF
            rw [hFb] at h6
            obtain ⟨hpsz, ks2, hkd, _⟩ := hD.kinded f F _ kr hF hkF
            have hframe : VFrameOk κ may ι A D call str P Goal f F.arity (kindSlots (as.map (ks'[·]!))) ks2
                { call := some (f, argv), body := F.body, free := F.free, slots := argv } := by
              refine ⟨hD.wf f F hF, hkd, Nat.zero_le _, rfl, hlta, fun i hi => absurd hi (Nat.not_lt_zero i),
                fun _ _ _ i hi => absurd hi (Nat.not_lt_zero i), fun _ _ i hi => absurd hi (Nat.not_lt_zero i), ?_⟩
              obtain ⟨slot, k1, k2, k3⟩ := hh.ghost
              obtain ⟨a1, a2⟩ := args slot k1 k2
              refine ⟨_, a1, by rw [hargv]; exact a2, fun hgoal => ?_⟩
              have k4 := (Checked.down ⟨hD, S, hh.wf, hh.kinded, k1⟩ (k3 hgoal) fr.at_ hlt (by rw [hcall]; rfl)).resolve_right
                (fun hf => by obtain ⟨⟨d, hd⟩, _⟩ := hf; rw [hcall] at hd; cases hd)
              rw [bodyInl_node hh.wf.tree hlt, hcall] at k4
              simp only [nodeInl, S.call f F hF, callInl_Fits] at k4
              exact k4.2
            have hfrs := VFrames.call (fr := { call := some (f, argv), body := F.body, free := F.free, slots := argv }) rfl hF hkF hsize rfl rfl hframe hfr
            split at h6
            · obtain ⟨_, t4, h7, h8⟩ := bind_ok h6
              exact ih ((charge_data h7).trans e3) hP hC hG hfrs h8
            · exact ih e3 hP hC hG hfrs h6
      · next hge =>
        have he : fr.at_ = fr.body.size := by have := hh.le; omega
        cases hfr with
        | top a b c d e =>
          dsimp only at h2
          rw [a] at h2
          obtain ⟨h3, rfl⟩ := pure_ok h2
          simp only [Prod.mk.injEq] at h3
          obtain ⟨rfl, rfl, rfl⟩ := h3
          obtain ⟨k1, k2, k3⟩ := e.done hD S he
          rw [b, c] at k2
          rw [c] at k3
          exact ⟨e1, .refl hP, hC, hG, k1, k2, k3⟩
        | @call _ _ f args F ps _ k a b c d e i j l =>
          dsimp only at h2
          rw [a] at h2
          obtain ⟨k1, k2, k3⟩ := j.done hD S he
          rw [e, i] at k2
          rw [i] at k3
          refine ih e1 hP (fun f' args' r' hr => ?_) hG l h2
          rw [Std.HashMap.getElem?_insert] at hr
          split at hr
          · next he' =>
            rw [beq_iff_eq] at he'; cases he'; cases hr
            exact ⟨F, ps, k, b, c, d, by rw [← i]; exact j.slots, k1, k2, k3⟩
          · exact hC f' args' r' hr

/--
**A condition compiled means what is written** (rules.md §6.4, §6.5, §7.2).
`valueOf` gives a condition, resolved and with its kinds known, a value of
the program `P'`. That value is the condition with its calls written out:
it computes the same for all arguments and captures (`Den.val`), it has the
same interval, and the program's 64-bit check has found nothing exactly when
it had found nothing before and the condition with its calls written out
passes the check. `slot` are the expressions that the slots stand for: names,
in a condition of a clause or of a named pattern.
-/
theorem valueOf_ok {unit off nf ns : Nat} {counted : Bool} {slotsK : Array Slot} {ks : Array Kind} {body : Array RNode}
    {slots : Array Nat} {free : Array Bool} {slot : Nat → Inl} {P P' : Prog} {calls calls' : Calls} {r : Nat} {t t' : LoadSt FileSt}
    (hA : ∀ lam ρ, A lam ρ → ∀ k, VOk D (lam k)) (ht : t.data = D) (hP : ProgOk D P) (hC : CallsOk κ may ι A D call str P calls)
    (C : Checked κ may D call str nf ns body slotsK ks free slot)
    (hd : ∀ j, j < ns → Den D κ ι A P slots[j]! (slot j)) (hf : ∀ j, j < ns → (slot j).Fits κ ι)
    (h : valueOf P calls body free slots unit off counted t = .ok (r, P', calls') t') :
    t'.data = D ∧ Grown D P P' ∧ CallsOk κ may ι A D call str P' calls' ∧ Den D κ ι A P' r (rootInl call str slot body) ∧
      (P'.unfit = none ↔ P.unfit = none ∧ (rootInl call str slot body).Fits κ ι) ∧
      ∀ L : Key → Prop, (∀ j, j < ns → Within P L slots[j]!) → Within P' L r := by
  unfold valueOf at h
  obtain ⟨h1, h2⟩ := valueLoop_ok (Goal := P.unfit = none ∧ (rootInl call str slot body).Fits κ ι) C.file C.sem hA _ ht hP hC
    (fun hu hg => hu hg.1) (.top rfl rfl rfl rfl
      ⟨C.wf, C.kinded, Nat.zero_le _, rfl, fun j hj => (hd j hj).lt, fun i hi => absurd hi (Nat.not_lt_zero i),
        fun _ _ _ i hi => absurd hi (Nat.not_lt_zero i), fun _ _ i hi => absurd hi (Nat.not_lt_zero i), slot, C.slots, hd, fun h => h.2⟩) h
  have g := h2.grown
  obtain ⟨h3, h4⟩ := h2.den slot C.slots fun j hj => (hd j hj).le g.old g.new g.le
  refine ⟨h1, g, h2.calls, h3, ⟨fun hu => ⟨g.unfit hu, h4 hu hf⟩, fun hg => ?_⟩, fun L hL => h2.within L fun j hj => (hL j hj).le g.le⟩
  cases hu : P'.unfit with
  | none => rfl
  | some e => exact absurd hg (h2.dead (by rw [hu]; simp))

end Haus.Compiled
