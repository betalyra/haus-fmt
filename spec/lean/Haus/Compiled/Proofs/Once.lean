import Haus.Compiled.Proofs.FileCounts
import Haus.Compiled.Proofs.PatternWork
import Haus.RuleLang.Proofs.UseWork

/-!
# Everything written counts (core §14, rules.md §7.2, §7.3)

Work that no cost stands for can be made as large as one likes: `p*0` counted
one node whatever `p` is, and `("a"*0..99999999999)*0` was built. So:

* **patterns**: every node written, but parentheses, is one of the `N` that a
  use counts (`written_le`), and the core that is built for it is at most two
  nodes for each of them, and one for each entry of the conditions that its
  named patterns bring with them (`coreSize_le`): both are charged before;
* **conditions**: every node written, but parentheses, counts one at least
  (`ENode.count_pos`, `resolveExp_count`);
* **types**: `Haus.Compiled.Proofs.OnceTypes`.

A new kind of node that counted nothing would have no proof here.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Patterns: what is written -/

mutual
/-- The nodes of a pattern as it is written, its named patterns inlined; parentheses are none. -/
def PTree.written : PTree → Nat
  | .nothing | .lit _ | .set _ => 1
  | .group p => p.written
  | .seq ps | .alt ps => 1 + PTree.writtenL ps
  | .opt p | .star p | .cap p | .count p _ _ => 1 + p.written
def PTree.writtenL : List PTree → Nat
  | [] => 0
  | p :: ps => p.written + PTree.writtenL ps
end

mutual
/-- **Every node written counts**: `N` is at least their number, whatever the counts (`p*0`) around them. -/
theorem written_le : ∀ t : PTree, t.written ≤ t.nodes
  | .nothing | .set _ => Nat.le_refl _
  | .lit _ => Nat.le_add_right _ _
  | .group p => written_le p
  | .seq ps | .alt ps => Nat.add_le_add_left (writtenL_le ps) 1
  | .opt p | .star p | .cap p => Nat.add_le_add_left (written_le p) 1
  | .count p _ (some hi) => by
    have := written_le p
    have : p.nodes ≤ max 1 hi * p.nodes := Nat.le_mul_of_pos_left _ (by omega)
    simp only [PTree.written, PTree.nodes]; omega
  | .count p _ none => by have := written_le p; simp only [PTree.written, PTree.nodes]; omega
theorem writtenL_le : ∀ ps : List PTree, PTree.writtenL ps ≤ PTree.nodesL ps
  | [] => Nat.le_refl _
  | p :: ps => Nat.add_le_add (written_le p) (writtenL_le ps)
end

/-! ## Patterns: what is built

`c.nodes + 1` is what a core weighs: joining two adds their weights, with the
node that joins them. -/

theorem seqC_nodes (a b : Core) : (seqC a b).nodes + 1 ≤ (a.nodes + 1) + (b.nodes + 1) := by
  unfold seqC; split <;> simp only [Core.nodes] <;> omega
theorem optC_nodes (a : Core) : (optC a).nodes ≤ a.nodes + 1 := by cases a <;> simp [optC, Core.nodes]
theorem starC_nodes (a : Core) : (starC a).nodes ≤ a.nodes + 1 := by cases a <;> simp [starC, Core.nodes]

/-- What the cores weigh together. -/
def coresWeight (l : List Core) : Nat := (l.map fun c => c.nodes + 1).sum

theorem range'_weight (cs : Array Core) (lo mid hi : Nat) (h1 : lo ≤ mid) (h2 : mid ≤ hi) :
    ((List.range' lo (hi - lo)).map fun i => cs[i]!.nodes + 1).sum =
      ((List.range' lo (mid - lo)).map fun i => cs[i]!.nodes + 1).sum + ((List.range' mid (hi - mid)).map fun i => cs[i]!.nodes + 1).sum := by
  rw [← List.sum_append_nat, ← List.map_append]
  have := List.range'_append_1 (s := lo) (m := mid - lo) (n := hi - mid)
  rw [show lo + (mid - lo) = mid by omega, show (mid - lo) + (hi - mid) = hi - lo by omega] at this
  rw [this]

theorem seqTree_nodes (cs : Array Core) : ∀ (f lo hi : Nat), lo < hi → hi - lo ≤ f →
    (seqTree cs f lo hi).nodes + 1 ≤ ((List.range' lo (hi - lo)).map fun i => cs[i]!.nodes + 1).sum
  | 0, lo, hi, h, hf => by omega
  | f + 1, lo, hi, h, hf => by
    unfold seqTree
    simp only [show ¬hi ≤ lo by omega, ite_false, beq_iff_eq]
    by_cases h2 : hi = lo + 1
    · subst h2; simp
    · simp only [h2, ite_false]
      have h3 := seqTree_nodes cs f lo ((lo + hi) / 2) (by omega) (by omega)
      have h4 := seqTree_nodes cs f ((lo + hi) / 2) hi (by omega) (by omega)
      rw [range'_weight cs lo ((lo + hi) / 2) hi (by omega) (by omega)]
      exact Nat.le_trans (seqC_nodes _ _) (Nat.add_le_add h3 h4)

theorem altTree_nodes (cs : Array Core) : ∀ (f lo hi : Nat), lo < hi → hi - lo ≤ f →
    (altTree cs f lo hi).nodes + 1 ≤ ((List.range' lo (hi - lo)).map fun i => cs[i]!.nodes + 1).sum
  | 0, lo, hi, h, hf => by omega
  | f + 1, lo, hi, h, hf => by
    unfold altTree
    by_cases h2 : hi ≤ lo + 1
    · obtain rfl : hi = lo + 1 := by omega
      simp
    · simp only [h2, ite_false]
      have h3 := altTree_nodes cs f lo ((lo + hi) / 2) (by omega) (by omega)
      have h4 := altTree_nodes cs f ((lo + hi) / 2) hi (by omega) (by omega)
      rw [range'_weight cs lo ((lo + hi) / 2) hi (by omega) (by omega)]
      refine Nat.le_trans ?_ (Nat.add_le_add h3 h4)
      split <;> simp only [Core.nodes] <;> omega

theorem range'_all (cs : Array Core) : ((List.range' 0 (cs.size - 0)).map fun i => cs[i]!.nodes + 1).sum = coresWeight cs.toList := by
  unfold coresWeight
  congr 1
  apply List.ext_getElem
  · simp
  · intro i h1 h2
    simp only [List.length_map, List.length_range', Nat.sub_zero] at h1
    simp [getElem!_pos cs i h1]

theorem seqsC_nodes (cs : Array Core) : (seqsC cs).nodes + 1 ≤ 2 + coresWeight cs.toList := by
  unfold seqsC
  by_cases h : cs.size = 0
  · rw [h]; exact Nat.le_add_right 2 _
  · have := seqTree_nodes cs cs.size 0 cs.size (by omega) (by omega)
    rw [range'_all] at this; omega

theorem altsC_nodes (cs : Array Core) : (altsC cs).nodes + 1 ≤ 2 + coresWeight cs.toList := by
  unfold altsC
  by_cases h : cs.size = 0
  · rw [h]; exact Nat.le_add_right 2 _
  · have := altTree_nodes cs cs.size 0 cs.size (by omega) (by omega)
    rw [range'_all] at this; omega

theorem litC_nodes (s : String) : (litC s).nodes + 1 ≤ 2 * (1 + s.length) := by
  refine Nat.le_trans (seqsC_nodes _) ?_
  have : ∀ l : List Char, coresWeight (l.map fun c => .sym 0 [(c.toNat, c.toNat)]) = 2 * l.length := by
    intro l
    induction l with
    | nil => rfl
    | cons c l ih => simp only [coresWeight, List.map_cons, List.sum_cons, Core.nodes, List.length_cons] at *; omega
  rw [Array.toList_map, List.toList_toArray, this, String.length_toList]; omega

theorem copiesC_nodes (p : Core) : ∀ (f n : Nat), 0 < n → n ≤ f → (copiesC p f n).nodes + 1 ≤ n * (p.nodes + 1)
  | 0, n, h, hf => by omega
  | f + 1, n, h, hf => by
    unfold copiesC
    simp only [beq_iff_eq, show ¬n = 0 by omega, ite_false]
    by_cases h1 : n = 1
    · subst h1; simp
    · simp only [h1, ite_false]
      have ih := copiesC_nodes p f (n / 2) (by omega) (by omega)
      have h2 := seqC_nodes (copiesC p f (n / 2)) (copiesC p f (n / 2))
      have h3 : n * (p.nodes + 1) = n / 2 * (p.nodes + 1) + n / 2 * (p.nodes + 1) + n % 2 * (p.nodes + 1) := by
        rw [← Nat.add_mul, ← Nat.add_mul]; congr 1; omega
      split
      · next ho =>
        rw [ho] at h3
        have := seqC_nodes (seqC (copiesC p f (n / 2)) (copiesC p f (n / 2))) p
        omega
      · omega

theorem upToC_nodes (p : Core) : ∀ n, 0 < n → (upToC p n).nodes + 1 ≤ n * (p.nodes + 2)
  | 0, h => by omega
  | 1, _ => by have := optC_nodes p; show (optC p).nodes + 1 ≤ _; omega
  | n + 2, _ => by
    have ih := upToC_nodes p (n + 1) (by omega)
    have h1 := optC_nodes (seqC p (upToC p (n + 1)))
    have h2 := seqC_nodes p (upToC p (n + 1))
    rw [show n + 2 = (n + 1) + 1 by omega, Nat.succ_mul]
    show (optC (seqC p (upToC p (n + 1)))).nodes + 1 ≤ _
    omega

theorem seqC_eps (a : Core) : seqC a .eps = a := by cases a <;> rfl

theorem countC_nodes (p : Core) (lo : Nat) (hi : Option Nat) : (countC p lo hi).nodes + 1 ≤ 2 + lo * (p.nodes + 1) + match hi with
    | some hi => (hi - lo) * (p.nodes + 2)
    | none => p.nodes + 2 := by
  by_cases hp : p = .eps
  · subst hp; show 1 + 1 ≤ _; omega
  have hc : (copiesC p lo lo).nodes + 1 ≤ lo * (p.nodes + 1) ∨ copiesC p lo lo = .eps := by
    cases lo with
    | zero => exact .inr rfl
    | succ n => exact .inl (copiesC_nodes p _ _ (Nat.succ_pos _) (Nat.le_refl _))
  have join : ∀ (d : Core) (k : Nat), (d.nodes + 1 ≤ k ∨ d = .eps) → (seqC (copiesC p lo lo) d).nodes + 1 ≤ 2 + lo * (p.nodes + 1) + k := fun d k hd => by
    rcases hc with hc | hc <;> rcases hd with hd | hd
    · have := seqC_nodes (copiesC p lo lo) d; omega
    · rw [hd, seqC_eps]; omega
    · rw [hc]; show d.nodes + 1 ≤ _; omega
    · rw [hc, hd]; show 1 + 1 ≤ _; omega
  rw [countC_eq p lo hi hp]
  cases hi with
  | none => exact join _ _ (.inl (Nat.succ_le_succ (starC_nodes p)))
  | some hi =>
    refine join _ ((hi - lo) * (p.nodes + 2)) ?_
    cases h : hi - lo with
    | zero => exact .inr rfl
    | succ n => exact .inl (upToC_nodes p (n + 1) (Nat.succ_pos n))

theorem shiftTags_nodes (n : Nat) : ∀ e : Core, (shiftTags n e).nodes = e.nodes
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp only [shiftTags, Core.nodes, shiftTags_nodes n a, shiftTags_nodes n b]
  | .opt a | .star a | .tag _ a => by simp only [shiftTags, Core.nodes, shiftTags_nodes n a]

/-! ## Patterns: the core against what is charged -/

/-- What is built is paid by what is counted, where nothing is cut off (`sat`). -/
def CorePaid (c : Core) (f : PFacts) : Prop :=
  f.nodes < 2 ^ 26 → f.condEntries < 2 ^ 26 → c.nodes + 1 ≤ 2 * f.nodes + f.condEntries

theorem sat_lt {a : Nat} (h : sat a < 2 ^ 26) : sat a = a := by simp only [sat] at *; omega

def CoresPaid (cores : Array Core) (facts : Array PFacts) : Prop := cores.size = facts.size ∧ ∀ j : Nat, CorePaid cores[j]! facts[j]!

/-- The named patterns of a file so far. -/
def EnvPaid (env : Env) : Prop := ∀ q : Nat, CorePaid env.pats[q]!.core env.pats[q]!.facts

theorem CoresPaid.push {cores : Array Core} {facts : Array PFacts} (h : CoresPaid cores facts) {c : Core} {f : PFacts} (hc : CorePaid c f) :
    CoresPaid (cores.push c) (facts.push f) := by
  refine ⟨by simp [h.1], fun j => ?_⟩
  rw [get!_push, get!_push, h.1]
  split
  · exact hc
  · exact h.2 j

/-- The parts of a sequence or an alternative together. -/
theorem foldl_paid {cores : Array Core} {facts : Array PFacts} (h : CoresPaid cores facts) (op : PFacts → PFacts → PFacts)
    (hn : ∀ a b, (op a b).nodes = sat (a.nodes + b.nodes)) (hc : ∀ a b, (op a b).condEntries = sat (a.condEntries + b.condEntries)) :
    ∀ (as : List Nat) (f : PFacts), let g := as.foldl (fun (f : PFacts) a => op f facts[a]!) f
      g.nodes < 2 ^ 26 → g.condEntries < 2 ^ 26 → f.nodes < 2 ^ 26 ∧ f.condEntries < 2 ^ 26 ∧
        2 * f.nodes + f.condEntries + coresWeight (as.map fun a => cores[a]!) ≤ 2 * g.nodes + g.condEntries
  | [], f => fun h1 h2 => ⟨h1, h2, Nat.le_refl _⟩
  | a :: as, f => fun h1 h2 => by
    obtain ⟨h3, h4, h5⟩ := foldl_paid h op hn hc as (op f facts[a]!) h1 h2
    rw [hn] at h3 h5
    rw [hc] at h4 h5
    have e3 := sat_lt h3
    have e4 := sat_lt h4
    rw [e3] at h3 h5
    rw [e4] at h4 h5
    have := h.2 a (by omega) (by omega)
    refine ⟨by omega, by omega, Nat.le_trans ?_ h5⟩
    simp only [coresWeight, List.map_cons, List.sum_cons]; omega

/-- **The core of a node** is paid by its counts. -/
theorem nodeCore_paid {env : Env} (he : EnvPaid env) {cores : Array Core} {facts : Array PFacts} (h : CoresPaid cores facts) (t : Nat)
    (n : PNode) (hn : n.countsOk = true) : CorePaid (nodeCore env cores t n) (nodeFacts env facts n) := by
  cases n with
  | lit s =>
    intro h1 _
    simp only [nodeFacts] at h1 ⊢
    rw [sat_lt h1]
    exact Nat.le_trans (litC_nodes s) (Nat.le_add_right _ _)
  | range a b => exact fun _ _ => Nat.le_refl 2
  | name n =>
    simp only [nodeCore, nodeFacts]
    cases env.find? n with
    | none => exact fun _ _ => Nat.le_refl 2
    | some e => cases e with
      | chars s k d => exact fun _ _ => Nat.le_refl 2
      | pat q =>
        simp only
        split
        · exact he q
        · intro h1 h2; rw [shiftTags_nodes]; exact he q h1 h2
  | group a => exact h.2 a
  | opt a =>
    intro h1 h2
    simp only [nodeCore, nodeFacts, PFacts.opt] at h1 h2 ⊢
    rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
    have := h.2 a (by omega) h2
    have := optC_nodes cores[a]!
    omega
  | star a =>
    intro h1 h2
    simp only [nodeCore, nodeFacts, PFacts.star] at h1 h2 ⊢
    rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
    have := h.2 a (by omega) h2
    have := starC_nodes cores[a]!
    omega
  | cap x a r =>
    intro h1 h2
    simp only [nodeCore, nodeFacts, Core.nodes] at h1 h2 ⊢
    rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
    have := h.2 a (by omega) h2
    omega
  | count a lo hi =>
    intro h1 h2
    have h3 := countC_nodes cores[a]! lo hi
    simp only [nodeCore, nodeFacts, PNode.countsOk] at h1 h2 hn ⊢
    cases hi with
    | none =>
      simp only [PFacts.count] at h1 h2 h3 ⊢
      rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
      rw [sat_lt h2]; replace h2 := sat_lt h2 ▸ h2
      have h6 : (lo + 1) * facts[a]!.condEntries = lo * facts[a]!.condEntries + facts[a]!.condEntries := Nat.succ_mul _ _
      have h4 := h.2 a (by omega) (by omega)
      have h5 := Nat.mul_le_mul_left lo h4
      rw [Nat.mul_add lo (2 * _), Nat.mul_left_comm] at h5
      omega
    | some hi =>
      simp only [Option.all_some, decide_eq_true_eq] at hn
      simp only [PFacts.count] at h1 h2 h3 ⊢
      rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
      rw [sat_lt h2]; replace h2 := sat_lt h2 ▸ h2
      have m1 : facts[a]!.nodes ≤ max 1 hi * facts[a]!.nodes := Nat.le_mul_of_pos_left _ (by omega)
      have m2 : facts[a]!.condEntries ≤ max 1 hi * facts[a]!.condEntries := Nat.le_mul_of_pos_left _ (by omega)
      have h4 := h.2 a (by omega) (by omega)
      have h5 := Nat.mul_le_mul (show hi ≤ max 1 hi by omega) h4
      rw [Nat.mul_add (max 1 hi) (2 * _), Nat.mul_left_comm] at h5
      have h6 : lo * (cores[a]!.nodes + 1) + (hi - lo) * (cores[a]!.nodes + 1) = hi * (cores[a]!.nodes + 1) := by
        rw [← Nat.add_mul]; congr 1; omega
      have h7 : (hi - lo) * (cores[a]!.nodes + 2) = (hi - lo) * (cores[a]!.nodes + 1) + (hi - lo) := Nat.mul_succ _ _
      omega
  | seq as =>
    intro h1 h2
    simp only [nodeCore, nodeFacts] at h1 h2 ⊢
    rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
    rw [← Array.foldl_toList] at h1 h2 ⊢
    obtain ⟨-, -, h3⟩ := foldl_paid h PFacts.seq (fun _ _ => rfl) (fun _ _ => rfl) as.toList PFacts.unit (by omega) h2
    have h4 := seqsC_nodes (as.map fun a => cores[a]!)
    rw [Array.toList_map] at h4
    omega
  | alt as =>
    intro h1 h2
    have h4 := altsC_nodes (as.map fun a => cores[a]!)
    rw [Array.toList_map] at h4
    simp only [nodeCore, nodeFacts] at h1 h2 ⊢
    rw [sat_lt h1]; replace h1 := sat_lt h1 ▸ h1
    cases hl : as.toList with
    | nil => rw [hl] at h4; exact Nat.le_trans h4 (Nat.le_refl 2)
    | cons b bs =>
      rw [hl] at h1 h2 h4
      simp only at h1 h2 ⊢
      obtain ⟨h5, h6, h3⟩ := foldl_paid h PFacts.alt (fun _ _ => rfl) (fun _ _ => rfl) bs facts[b]! (by omega) h2
      have := h.2 b h5 h6
      simp only [coresWeight, List.map_cons, List.sum_cons] at h3 h4
      omega

/-! ## Patterns: the core of a use -/

theorem buildGo_paid {env : Env} (he : EnvPaid env) (ranges : Array (Option (Int × Int))) :
    ∀ (ns : List PNode) (cores : Array Core) (facts : Array PFacts) (next : Nat) (checks : Array PCheck) (caps : Array Nat)
      (s s' : LoadSt FileSt) (B : Built), CoresPaid cores facts → (∀ n ∈ ns, n.countsOk = true) →
      buildPat.go env ranges ns cores next checks caps s = .ok B s' →
      CorePaid B.core (ns.foldl (fun fs n => fs.push (nodeFacts env fs n)) facts).back!
  | [], cores, facts, _, _, _, _, _, _, h, _, hr => by
    obtain ⟨rfl, -⟩ := pure_ok hr
    simp only [List.foldl_nil, back!_eq, ← h.1]
    exact h.2 _
  | n :: ns, cores, facts, next, checks, caps, s, s', B, h, hc, hr => by
    unfold buildPat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨next', checks', caps'⟩, t', _, hr⟩ := bind_ok hr
    exact buildGo_paid he ranges ns _ _ next' checks' caps' _ _ B
      (h.push (nodeCore_paid he h next n (hc n List.mem_cons_self))) (fun m hm => hc m (List.mem_cons_of_mem _ hm)) hr

theorem scopeGo_facts {env : Env} (off : Nat) (rep opt : Array Bool) :
    ∀ (ns : List PNode) (i : Nat) (facts : Array PFacts) (caps : Array Cap)
      (bound : Std.HashSet String) (s s' : LoadSt FileSt) (r : Array PFacts × Array Cap × Std.HashSet String),
      scopePat.go env off rep opt ns i facts caps bound s = .ok r s' → r.1 = ns.foldl (fun fs n => fs.push (nodeFacts env fs n)) facts
  | [], _, _, _, _, _, _, _, h => by obtain ⟨rfl, -⟩ := pure_ok h; rfl
  | n :: ns, i, facts, caps, bound, s, s', r, hr => by
    unfold scopePat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨caps', bound'⟩, t', _, hr⟩ := bind_ok hr
    exact scopeGo_facts off rep opt ns (i + 1) _ caps' bound' _ _ r hr

/-- What `sizePat` lets through was charged whole. -/
theorem sizePat_charged {env : Env} {f : PFacts} {caps : Array Cap} {off : Nat} {s s' : LoadSt FileSt}
    {r : Array (Option (Int × Int)) × Option String × Nat} (h : sizePat env f caps off s = .ok r s') :
    entryWeight * (f.nodes + f.condEntries) ≤ loadBudget := by
  unfold sizePat at h
  dsimp only at h
  split at h
  · obtain ⟨_, _, h1, _⟩ := bind_ok h; cases h1
  · obtain ⟨_, _, h1, _⟩ := bind_ok h
    exact charge_le h1

/--
**What is built for a use was charged**: the core of a pattern whose scope and
size loading accepted has less than two nodes for each of the `N` it counts,
and one for each entry of the conditions and ranges that its named patterns
bring with them (a named pattern with conditions is marked in the core).
`sizePat` charges `N` and those entries before. Its positions and their runs
are at most `P` and `R` (`use_counts`).
-/
theorem coreSize_le {env : Env} (he : EnvPaid env) {p : Pat} {bound bound' : Std.HashSet String} {off off' : Nat}
    {s s' t t' u u' : LoadSt FileSt} {facts : Array PFacts} {caps caps' : Array Cap}
    (h1 : scopePat env p bound off s = .ok (facts, caps, bound') s')
    {r : Array (Option (Int × Int)) × Option String × Nat} (h2 : sizePat env facts.back! caps' off' t = .ok r t')
    {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built} (h3 : buildPat env p ranges first u = .ok B u') :
    B.core.nodes < 2 * facts.back!.nodes + facts.back!.condEntries := by
  have hb := sizePat_charged h2
  simp only [entryWeight, loadBudget] at hb
  unfold scopePat at h1
  obtain ⟨⟨rep, opt⟩, _, _, h1⟩ := bind_ok h1
  have e : facts = _ := scopeGo_facts off rep opt p.toList 0 _ #[] bound _ _ _ h1
  have h0 : CoresPaid (Array.mkEmpty p.size) (Array.mkEmpty p.size) := ⟨rfl, fun j => by
    rw [show (Array.mkEmpty p.size : Array Core)[j]! = default from get!_empty j, show (Array.mkEmpty p.size : Array PFacts)[j]! = default from get!_empty j]
    exact fun _ _ => Nat.le_refl 2⟩
  have := buildGo_paid he ranges p.toList _ _ first #[] #[] _ _ B h0 (scopeGo_countsOk off rep opt p.toList 0 _ #[] bound _ _ _ h1) h3
  rw [← e] at this
  exact this (by omega) (by omega)

/-! ## Conditions -/

/-- Every answer of `x` is one that `P` holds for. -/
def Says {σ α : Type} (x : M σ α) (P : α → Prop) : Prop := ∀ s a t, x s = .ok a t → P a

section
variable {σ α β : Type} {P : α → Prop} {Q : β → Prop}
theorem Says.pure {a : α} (h : P a) : Says (Pure.pure a : M σ α) P := fun _ _ _ hr => (pure_ok hr).1 ▸ h
theorem Says.bind {x : M σ α} {f : α → M σ β} (hx : Says x P) (hf : ∀ a, P a → Says (f a) Q) : Says (x >>= f) Q := fun _ _ _ h => by
  obtain ⟨a, _, h1, h2⟩ := bind_ok h
  exact hf a (hx _ _ _ h1) _ _ _ h2
theorem Says.after {x : M σ α} {f : α → M σ β} (hf : ∀ a, Says (f a) Q) : Says (x >>= f) Q := fun _ _ _ h => by
  obtain ⟨a, _, _, h2⟩ := bind_ok h
  exact hf a _ _ _ h2
theorem Says.imp {x : M σ α} {P' : α → Prop} (h : Says x P) (hP : ∀ a, P a → P' a) : Says x P' := fun s a t hr => hP a (h s a t hr)
theorem Says.bad {u o : Nat} {r : String} : Says (badRule u o r : M σ α) P := fun _ _ _ h => nomatch h
theorem Says.throw {e : Err} : Says (throw e : M σ α) P := fun _ _ _ h => nomatch h
theorem Says.ite {c : Prop} [Decidable c] {x y : M σ α} (hx : c → Says x P) (hy : ¬c → Says y P) : Says (if c then x else y) P := by
  split
  · next h => exact hx h
  · next h => exact hy h
end

/-- What a node of an expression counts (rules.md §7.2): one, and one for each literal of a set. Of the two nodes of `has(x)`, its name counts. -/
def ENode.count : ENode → Nat
  | .paren _ | .has _ => 0
  | .set _ ls => 1 + ls.size
  | _ => 1

/-- **Every node of a condition counts**, but parentheses and `has(…)`, whose name does. -/
theorem ENode.count_pos (n : ENode) : 1 ≤ n.count ∨ (∃ a, n = .paren a) ∨ ∃ as, n = .has as := by
  cases n <;> simp [ENode.count]

theorem resolveNode_count (sc : Scope) (e : Exp) (u o : Nat) (out : Array RNode) (n : ENode) : Says (resolveNode sc e u o out n) fun r => r.2.2 = n.count := by
  unfold resolveNode
  cases n <;> dsimp only
  case num | paren | neg | not | cmp | range | and | or | ite => exact .pure rfl
  case str | var | set => exact .after fun _ => .pure rfl
  case dflt =>
    refine .ite (fun _ => .after fun _ => .after fun _ => ?_) fun _ => .after fun _ => ?_
    all_goals split <;> exact .after fun _ => .pure rfl
  case bin op a b => split <;> first | exact .pure rfl | exact .ite (fun _ => .after fun _ => .pure rfl) fun _ => .pure rfl
  case len => split <;> first | exact .pure rfl | exact .bad
  case has =>
    have h : ∀ (as : List Nat), Says (match as with
        | [a] => (match e[a]! with
          | .var x => (match sc.slots.get? x with
              | some i => pure i
              | none => badRule u o (if sc.inFn then s!"{x} is not a parameter" else s!"{x} is not defined here") : RM Nat) >>= fun k => pure (out.set! a (.name k), .has k, 0)
          | _ => badRule u o "has(…) takes a capture")
        | _ => badRule u o "has(…) takes one capture" : RM (Array RNode × RNode × Nat)) fun r => r.2.2 = 0 := fun as => by
      split
      · split
        · exact .after fun _ => .pure rfl
        · exact .bad
      · exact .bad
    exact .ite (fun _ => .after fun _ => h _) fun _ => h _
  case call =>
    refine .after fun _ => ?_
    split
    · exact .bad
    · refine .after fun _ => .ite (fun _ => .after fun _ => ?_) fun _ => ?_
      all_goals exact .ite (fun _ => .after fun _ => .pure rfl) fun _ => .pure rfl

theorem resolveNodes_count (sc : Scope) (e : Exp) (u o : Nat) : ∀ (ns : List ENode) (out : Array RNode) (w : Nat),
    Says (resolveNodes sc e u o ns out w) fun r => r.2 = w + (ns.map ENode.count).sum
  | [], _, _ => .pure rfl
  | n :: ns, out, w => by
    unfold resolveNodes
    refine .after fun _ => .bind (resolveNode_count sc e u o out n) fun r hr => ?_
    obtain ⟨out', y, w'⟩ := r
    dsimp only at hr ⊢
    subst hr
    intro s a t h
    have := resolveNodes_count sc e u o ns _ _ s a t h
    simp only [List.map_cons, List.sum_cons]; omega

/--
**What an expression counts**: each of its nodes as `ENode.count` says, and
one at least. This is what a condition, an end of a capture's range and each
call of a function are charged.
-/
theorem resolveExp_count (sc : Scope) (e : Exp) (u o : Nat) : Says (resolveExp sc e u o) fun r => r.2 = sumOf ENode.count e ∧ 1 ≤ r.2 := by
  unfold resolveExp
  refine .bind (resolveNodes_count sc e u o e.toList _ 0) fun r hr => ?_
  obtain ⟨body, w⟩ := r
  dsimp only at hr ⊢
  refine .ite (fun hb => .pure ⟨by rw [hr, Nat.zero_add]; rfl, ?_⟩) fun _ => .throw
  simp only [Bool.and_eq_true, decide_eq_true_eq, bodySteps_eq, stepsPerNode] at hb
  have := bodyOk_steps hb.1
  show 1 ≤ w; omega

/-! ## Named patterns -/

theorem patConds_count (env : Env) (k : Names) : ∀ (conds : List Cond) (cs : Array (PCond × Nat)), (∀ x ∈ cs, 1 ≤ x.2) →
    Says (patConds env k conds cs) fun r => r.size = cs.size + conds.length ∧ ∀ x ∈ r, 1 ≤ x.2
  | [], _, h => .pure ⟨rfl, h⟩
  | c :: conds, cs, h => by
    unfold patConds
    split
    · exact .bad
    · refine .bind (resolveExp_count _ _ _ _) fun r hr => .after fun _ => .after fun _ => ?_
      intro s a t h'
      obtain ⟨h1, h2⟩ := patConds_count env k conds _ (fun x hx => by
        rcases Array.mem_push.mp hx with hx | rfl
        · exact h x hx
        · exact hr.2) s a t h'
      exact ⟨by rw [h1, Array.size_push, List.length_cons]; omega, h2⟩

/-- Every end of `x` has charged `k` entries more at least. -/
def Charges {σ α : Type} (k : Nat) (x : M σ α) : Prop := ∀ s a t, x s = .ok a t → s.entries + k ≤ t.entries

section
variable {σ α β γ : Type} {k m : Nat}
theorem Charges.pure {a : α} : Charges 0 (Pure.pure a : M σ α) := fun _ _ _ h => (pure_ok h).2 ▸ Nat.le_refl _
theorem Charges.bind {x : M σ α} {f : α → M σ β} (hx : Charges k x) (hf : ∀ a, Charges m (f a)) : Charges (k + m) (x >>= f) := fun _ _ _ h => by
  obtain ⟨a, _, h1, h2⟩ := bind_ok h
  have := hx _ _ _ h1; have := hf a _ _ _ h2; omega
theorem Charges.le {x : M σ α} (h : Charges k x) (hm : m ≤ k) : Charges m x := fun s a t hr => by have := h s a t hr; omega
theorem Charges.bind0 {x : M σ α} {f : α → M σ β} (hx : Charges 0 x) (hf : ∀ a, Charges m (f a)) : Charges m (x >>= f) := (hx.bind hf).le (by omega)
theorem Charges.throw {e : Err} : Charges k (throw e : M σ α) := fun _ _ _ h => nomatch h
theorem Charges.tick {n : Nat} : Charges 0 (Compiled.tick n : M σ Unit) := fun _ _ _ h => by cases h; exact Nat.le_refl _
theorem Charges.get {f : LoadSt σ → M σ β} (h : ∀ s, Charges m (f s)) : Charges m (MonadState.get >>= f) := fun s a t hr => h s s a t hr
theorem Charges.ite {c : Prop} [Decidable c] {x y : M σ α} (hx : Charges k x) (hy : Charges k y) : Charges k (if c then x else y) := by
  split
  · exact hx
  · exact hy
theorem Charges.charge {n u o : Nat} : Charges n (Compiled.charge n u o : M σ Unit) := fun s _ t h => by
  simp only [Compiled.charge, Bind.bind, EStateM.bind, MonadState.get, getThe, MonadStateOf.get, EStateM.get] at h
  split at h
  · cases h
  · cases h; exact Nat.le_refl _
theorem Charges.forIn {xs : List γ} {f : γ → β → M σ (ForInStep β)} (hf : ∀ x ∈ xs, ∀ b, Charges 0 (f x b)) (b : β) : Charges 0 (ForIn.forIn xs b f) := by
  induction xs generalizing b with
  | nil => rw [List.forIn_nil]; exact .pure
  | cons x xs ih =>
    rw [List.forIn_cons]
    refine (hf x List.mem_cons_self b).bind0 fun r => ?_
    cases r with
    | done b => exact .pure
    | yield b => exact ih (fun y hy => hf y (List.mem_cons_of_mem _ hy)) b
/-- A loop that isn't left out: what its first round charges is charged. -/
theorem Charges.first {xs : List γ} (hne : xs ≠ []) {f : γ → β → M σ (ForInStep β)} (hf : ∀ x ∈ xs, ∀ b, Charges k (f x b)) (b : β) : Charges k (ForIn.forIn xs b f) := by
  cases xs with
  | nil => exact absurd rfl hne
  | cons x xs =>
    rw [List.forIn_cons]
    refine ((hf x List.mem_cons_self b).bind (m := 0) fun r => ?_)
    cases r with
    | done b => exact .pure
    | yield b => exact .forIn (fun y hy b => (hf y (List.mem_cons_of_mem _ hy) b).le (Nat.zero_le _)) b
end

theorem valueLoop_charges (u o : Nat) (c : Bool) : ∀ (m : Nat) (fr : List VFrame) (P : Prog) (calls : Calls), Charges 0 (valueLoop u o c m fr P calls)
  | 0, _, _, _ => by unfold valueLoop; exact .throw
  | _ + 1, [], _, _ => by unfold valueLoop; exact .throw
  | m + 1, fr :: rest, P, calls => by
    unfold valueLoop
    refine Charges.tick.bind0 fun _ => ?_
    split
    · refine .get fun s => ?_
      dsimp only
      split
      · refine Charges.tick.bind0 fun _ => ?_
        split
        · exact valueLoop_charges u o c m _ _ _
        · exact .ite ((Charges.charge.le (Nat.zero_le _)).bind0 fun _ => valueLoop_charges u o c m _ _ _) (valueLoop_charges u o c m _ _ _)
      · exact valueLoop_charges u o c m _ _ _
    · dsimp only
      split
      · exact .pure
      · exact valueLoop_charges u o c m _ _ _

/-- **A named pattern that loads** has a core that is paid by its counts, its mark by its conditions. -/
theorem loadPat_paid {env : Env} (he : EnvPaid env) {off : Nat} {body : Pat} {conds : Array Cond}
    {s s' : LoadSt FileSt} {P : PDef} {use : Use} (h : loadPat env off body conds s = .ok (P, use) s') : CorePaid P.core P.facts := by
  unfold loadPat at h
  obtain ⟨⟨facts, caps, bound⟩, _, h1, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨cs, _, hcs, h⟩ := bind_ok h
  obtain ⟨hcs1, hcs2⟩ := patConds_count env _ conds.toList #[] (by simp) _ _ _ hcs
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨_, _, _, h⟩ := bind_ok h
  obtain ⟨⟨ranges, unfit, own⟩, _, h2, h⟩ := bind_ok h
  dsimp only at h
  obtain ⟨s0, t0, h0, h⟩ := bind_ok h
  obtain ⟨_, t1, hl1, h⟩ := bind_ok h
  obtain ⟨_, t2, hl2, h⟩ := bind_ok h
  obtain ⟨s2, t3, h3', h⟩ := bind_ok h
  generalize (unfit <|> _ : Option String) = u at h
  cases u with
  | some e =>
    obtain ⟨_, _, h3, _⟩ := bind_ok h
    cases h3
  | none =>
    obtain ⟨B, _, h3, h⟩ := bind_ok h
    obtain ⟨⟨A, width⟩, _, _, h⟩ := bind_ok h
    obtain ⟨h4, -⟩ := pure_ok h
    simp only [Prod.mk.injEq] at h4
    obtain ⟨rfl, rfl⟩ := h4
    have hc := coreSize_le he h1 h2 h3
    intro _ h6
    dsimp only at h6 ⊢
    rw [sat_lt h6]
    cases hm : conds.isEmpty with
    | true =>
      have : B.core.nodes + 1 ≤ 2 * facts.back!.nodes + (facts.back!.condEntries + own + (s2.entries - s0.entries)) := by omega
      exact this
    | false =>
      have e0 : s0 = t0 := by cases h0; rfl
      have e2 : s2 = t2 := by cases h3'; rfl
      have hne : cs.toList ≠ [] := fun hn => by
        have : cs.size = 0 := by rw [← Array.length_toList, hn]; rfl
        rw [this, Array.length_toList] at hcs1
        have : conds = #[] := Array.eq_empty_of_size_eq_zero (by simpa using hcs1.symm)
        rw [this] at hm; cases hm
      simp only [Std.Legacy.Range.forIn_eq_forIn_range'] at hl1
      have g1 := Charges.forIn (fun i _ b => .pure) _ _ _ _ hl1
      rw [← Array.forIn_toList] at hl2
      have g2 := Charges.first (k := 1) hne (fun x hx b => (Charges.charge.bind (m := 0) fun _ => (valueLoop_charges _ _ _ _ _ _ _).bind0 fun _ => .pure).le (hcs2 x (Array.mem_toList_iff.mp hx))) _ _ _ _ hl2
      show B.core.nodes + 1 + 1 ≤ 2 * facts.back!.nodes + (facts.back!.condEntries + own + (s2.entries - s0.entries))
      rw [e0, e2]; omega

/-- **The named patterns of a file**, at any place of it: their cores are paid (`coreSize_le` asks for that). -/
theorem FileEnv.paid {u : Nat} {ds : List Def} {env : Env} {named : Array PTree} (h : FileEnv u ds env named) : EnvPaid env := by
  induction h with
  | nil => intro q; simp only [get!_empty]; exact fun _ _ => Nat.le_refl 2
  | chars _ _ ih | fn _ ih | type _ ih => exact ih
  | pat _ hp ih =>
    intro q
    simp only [get!_push]
    split
    · exact loadPat_paid ih hp
    · exact ih q

/--
**A use of a pattern, whole**: for a pattern whose scope and size loading
accepted at any place of a file, every node written is one of the `N`
charged, also in the named patterns it uses and inside a `p*0`; and what is
built for it is at most a constant times what is charged: its core
(`coreSize_le`), its positions and their runs.
-/
theorem use_once {i : Nat} {ds : List Def} {env : Env} {named : Array PTree} (he : FileEnv i ds env named) {p : Pat} {bound bound' : Std.HashSet String}
    {off off' : Nat} {s s' t t' u u' : LoadSt FileSt} {facts : Array PFacts} {caps caps' : Array Cap}
    (h1 : scopePat env p bound off s = .ok (facts, caps, bound') s')
    {r : Array (Option (Int × Int)) × Option String × Nat} (h2 : sizePat env facts.back! caps' off' t = .ok r t')
    {ranges : Array (Option (Int × Int))} {first : Nat} {B : Built} (h3 : buildPat env p ranges first u = .ok B u') :
    let f := facts.back!
    (treeOf env named p).written ≤ f.nodes ∧ B.core.nodes < 2 * f.nodes + f.condEntries ∧
      B.core.sets.length ≤ f.positions ∧ (B.core.sets.map List.length).sum ≤ f.runs := by
  obtain ⟨e1, e2, e3, h4, h5⟩ := use_counts he.ok h1 h2 h3
  dsimp only
  rw [PTree.nodes_counted] at e1
  exact ⟨by rw [e1]; exact written_le _, coreSize_le he.paid h1 h2 h3, by rw [e2]; exact h4, by rw [e3]; exact h5⟩

end Haus.Compiled
