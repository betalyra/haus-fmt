import Haus.Compiled.Proofs.Once
import Haus.Compiled.Proofs.Inlined

/-!
# Every node of a pattern counts in the whole (rules.md §7.3)

`patOk` says that the nodes of a pattern are one tree. So what its named
patterns bring with them, all added up, is at most what the facts of the whole
have: the entries that a use is charged for its conditions
(`names_entries`).
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.RuleLang

/-! ## Sums over a tree -/

def upTo (f : Nat → Nat) (n : Nat) : Nat := ((List.range n).map f).sum

theorem upTo_succ (f : Nat → Nat) (n : Nat) : upTo f (n + 1) = upTo f n + f n := by simp [upTo, List.range_succ]

theorem upTo_le {f g : Nat → Nat} : ∀ {n : Nat}, (∀ i, i < n → f i ≤ g i) → upTo f n ≤ upTo g n
  | 0, _ => Nat.le_refl _
  | n + 1, h => by
    rw [upTo_succ, upTo_succ]
    exact Nat.add_le_add (upTo_le fun i hi => h i (Nat.lt_succ_of_lt hi)) (h n (Nat.lt_succ_self n))

theorem upTo_add (f g : Nat → Nat) : ∀ n : Nat, upTo (fun i => f i + g i) n = upTo f n + upTo g n
  | 0 => rfl
  | n + 1 => by rw [upTo_succ, upTo_succ, upTo_succ, upTo_add f g n]; omega

theorem upTo_one (a c : Nat) : ∀ n : Nat, upTo (fun i => if i = a then c else 0) n ≤ c ∧ (n ≤ a → upTo (fun i => if i = a then c else 0) n = 0)
  | 0 => ⟨Nat.zero_le _, fun _ => rfl⟩
  | n + 1 => by
    obtain ⟨h1, h2⟩ := upTo_one a c n
    rw [upTo_succ]
    refine ⟨?_, fun h => ?_⟩
    · split
      · next h => rw [h2 (by omega)]; omega
      · exact h1
    · rw [h2 (by omega), ite_eq_right (by omega)]

/-- Numbers that are all in a list add up to no more than the list. -/
theorem upTo_mem (f : Nat → Nat) (n : Nat) : ∀ l : List Nat, upTo (fun i => if i ∈ l then f i else 0) n ≤ (l.map f).sum
  | [] => by
    have : upTo (fun i => if i ∈ ([] : List Nat) then f i else 0) n ≤ upTo (fun i => if i = n then 0 else 0) n := upTo_le fun i _ => by simp
    exact Nat.le_trans this (upTo_one n 0 n).1
  | a :: l => by
    have h1 : upTo (fun i => if i ∈ a :: l then f i else 0) n ≤ upTo (fun i => (if i = a then f a else 0) + if i ∈ l then f i else 0) n := upTo_le fun i _ => by
      by_cases h : i = a
      · subst h; simp
      · simp [h]
    rw [upTo_add] at h1
    have := (upTo_one a (f a) n).1
    have := upTo_mem f n l
    simp only [List.map_cons, List.sum_cons]; omega

theorem upTo_list {α : Type} [Inhabited α] (f : α → Nat) (xs : Array α) : upTo (fun i => f xs[i]!) xs.size = (xs.toList.map f).sum := by
  unfold upTo
  congr 1
  refine List.ext_getElem (by simp) fun i h1 h2 => ?_
  have : i < xs.size := by simpa using h1
  simp [this]

theorem upTo_flat (f : Nat → Nat) (k : Nat → List Nat) : ∀ n : Nat, (((List.range n).flatMap k).map f).sum = upTo (fun i => ((k i).map f).sum) n
  | 0 => rfl
  | n + 1 => by rw [upTo_succ, ← upTo_flat f k n]; simp [List.range_succ]

/-- What `patOk` says of a pattern. -/
structure PatTree (p : Pat) : Prop where
  kids : ∀ i, i < p.size → ∀ a ∈ p[i]!.kids, a < i
  used : ∀ i, i + 1 < p.size → ∃ j, j < p.size ∧ i ∈ p[j]!.kids

theorem marked_mem : ∀ (ns : List PNode) (used : Array Bool) (i : Nat), (ns.foldl (fun used (n : PNode) => n.kids.foldl (fun used a => used.set! a true) used) used)[i]! = true → used[i]! = true ∨ ∃ n ∈ ns, i ∈ n.kids
  | [], _, _, h => .inl h
  | n :: ns, used, i, h => by
    have one : ∀ (as : List Nat) (used : Array Bool), (as.foldl (fun used a => used.set! a true) used)[i]! = true → used[i]! = true ∨ i ∈ as := by
      intro as
      induction as with
      | nil => exact fun _ h => .inl h
      | cons a as ih =>
        intro used h
        rcases ih _ h with h | h
        · by_cases ha : a = i
          · exact .inr (ha ▸ List.mem_cons_self)
          · rw [getElem!_set_ne ha] at h; exact .inl h
        · exact .inr (List.mem_cons_of_mem _ h)
    rcases marked_mem ns _ i h with h | ⟨m, hm, h⟩
    · rcases one _ _ h with h | h
      · exact .inl h
      · exact .inr ⟨n, List.mem_cons_self, h⟩
    · exact .inr ⟨m, List.mem_cons_of_mem _ hm, h⟩

theorem patOk_tree {p : Pat} (h : patOk p = true) : PatTree p := by
  unfold patOk at h
  simp only [Bool.and_eq_true] at h
  have h1 := all_mapIdx h.1
  have h2 := all_mapIdx h.2
  refine ⟨fun i hi a ha => by simpa using List.all_eq_true.mp (h1 i hi) a ha, fun i hi => ?_⟩
  have h3 := h2 i (by omega)
  simp only [Bool.or_eq_true, beq_iff_eq] at h3
  rcases h3 with h3 | h3
  · rw [← Array.foldl_toList] at h3
    rcases marked_mem _ _ _ h3 with h3 | ⟨n, hn, h3⟩
    · have : i < p.size := by omega
      simp [this] at h3
    · obtain ⟨j, hj, rfl⟩ := Array.mem_iff_getElem.mp (Array.mem_toList_iff.mp hn)
      exact ⟨j, hj, by rw [getElem!_pos p j hj]; exact h3⟩
  · omega

/-- **What the nodes have, all added up, the whole has**, if each node has its own and what its parts have. -/
theorem PatTree.sum {p : Pat} (h : PatTree p) (hp : 0 < p.size) (g : PNode → Nat) (tot : Nat → Nat) (ht : ∀ i, i < p.size → g p[i]! + (p[i]!.kids.map tot).sum ≤ tot i) :
    (p.toList.map g).sum ≤ tot (p.size - 1) := by
  have h1 := upTo_le ht
  rw [upTo_add, upTo_list] at h1
  have h2 : upTo tot (p.size - 1) ≤ upTo (fun i => (p[i]!.kids.map tot).sum) p.size := by
    rw [← upTo_flat]
    refine Nat.le_trans (upTo_le fun i hi => ?_) (upTo_mem tot (p.size - 1) _)
    obtain ⟨j, hj, hk⟩ := h.used i (by omega)
    rw [ite_eq_left (List.mem_flatMap.mpr ⟨j, List.mem_range.mpr hj, hk⟩)]
    exact Nat.le_refl _
  have h3 : upTo tot p.size = upTo tot (p.size - 1) + tot (p.size - 1) := by
    rw [← upTo_succ]; congr 1; omega
  omega

/-! ## The entries of the conditions -/

/-- The entries of the conditions that a node brings with it itself: those of a named pattern. -/
def nameEntries (env : Env) : PNode → Nat
  | .name n => match env.find? n with
    | some (.pat q) => env.pats[q]!.facts.condEntries
    | _ => 0
  | _ => 0

/-- What a sequence or an alternative has is at least what its parts have. -/
theorem foldl_entries {facts : Array PFacts} (op : PFacts → PFacts → PFacts) (hc : ∀ a b, (op a b).condEntries = sat (a.condEntries + b.condEntries)) :
    ∀ (as : List Nat) (f : PFacts), (as.foldl (fun (f : PFacts) a => op f facts[a]!) f).condEntries < 2 ^ 26 →
      f.condEntries < 2 ^ 26 ∧ (∀ a ∈ as, facts[a]!.condEntries < 2 ^ 26) ∧ f.condEntries + (as.map fun a => facts[a]!.condEntries).sum ≤ (as.foldl (fun (f : PFacts) a => op f facts[a]!) f).condEntries
  | [], _, h => ⟨h, by simp, by simp⟩
  | a :: as, f, h => by
    obtain ⟨h1, h2, h3⟩ := foldl_entries op hc as _ h
    simp only [List.foldl_cons]
    rw [hc] at h1 h3
    have e := sat_lt h1
    rw [e] at h1 h3
    refine ⟨by omega, fun b hb => ?_, ?_⟩
    · rcases List.mem_cons.mp hb with rfl | hb
      · omega
      · exact h2 b hb
    · exact Nat.le_trans (by simp only [List.map_cons, List.sum_cons]; omega) h3

theorem nodeFacts_entries (env : Env) (facts : Array PFacts) (n : PNode) (h : (nodeFacts env facts n).condEntries < 2 ^ 26) :
    (∀ a ∈ n.kids, facts[a]!.condEntries < 2 ^ 26) ∧ nameEntries env n + (n.kids.map fun a => facts[a]!.condEntries).sum ≤ (nodeFacts env facts n).condEntries := by
  cases n with
  | lit s => exact ⟨by simp [PNode.kids], Nat.le_refl 0⟩
  | range a b => exact ⟨by simp [PNode.kids], Nat.le_refl 0⟩
  | name n =>
    refine ⟨by simp [PNode.kids], ?_⟩
    simp only [nameEntries, nodeFacts, PNode.kids]
    cases env.find? n with
    | none => exact Nat.le_refl 0
    | some e => cases e with
      | chars s k d => exact Nat.le_refl 0
      | pat q => simp
  | group a | opt a | star a | cap x a r =>
    simp only [nodeFacts, PFacts.opt, PFacts.star] at h ⊢
    exact ⟨by simpa [PNode.kids] using h, by simp [PNode.kids, nameEntries]⟩
  | count a lo hi =>
    have key : ∀ k : Nat, 1 ≤ k → sat (k * facts[a]!.condEntries) < 2 ^ 26 → facts[a]!.condEntries < 2 ^ 26 ∧ facts[a]!.condEntries ≤ sat (k * facts[a]!.condEntries) := fun k hk h => by
      have h1 := sat_lt h
      have h2 : facts[a]!.condEntries ≤ k * facts[a]!.condEntries := Nat.le_mul_of_pos_left _ hk
      omega
    cases hi with
    | none =>
      have := key (lo + 1) (by omega) h
      exact ⟨by simpa [PNode.kids] using this.1, by simpa [PNode.kids, nameEntries, nodeFacts, PFacts.count] using this.2⟩
    | some hi =>
      have := key (max 1 hi) (by omega) h
      exact ⟨by simpa [PNode.kids] using this.1, by simpa [PNode.kids, nameEntries, nodeFacts, PFacts.count] using this.2⟩
  | seq as =>
    simp only [nodeFacts, ← Array.foldl_toList] at h ⊢
    obtain ⟨-, h2, h3⟩ := foldl_entries PFacts.seq (fun _ _ => rfl) as.toList PFacts.unit h
    exact ⟨h2, by simpa [nameEntries, PNode.kids, PFacts.unit] using h3⟩
  | alt as =>
    simp only [nodeFacts, PNode.kids, nameEntries, Nat.zero_add] at h ⊢
    cases hl : as.toList with
    | nil => exact ⟨by simp, by simp⟩
    | cons b bs =>
      rw [hl] at h
      simp only at h ⊢
      obtain ⟨h1, h2, h3⟩ := foldl_entries PFacts.alt (fun _ _ => rfl) bs facts[b]! h
      refine ⟨fun a ha => ?_, by simpa using h3⟩
      rcases List.mem_cons.mp ha with rfl | ha
      · exact h1
      · exact h2 a ha

/-- Totals of the nodes, where nothing is cut off (`sat`). -/
theorem totals_exist {p : Pat} (hp : PatTree p) (g : PNode → Nat) (F : Nat → Nat) (hF : ∀ i, i < p.size → F i < 2 ^ 26 → (∀ a ∈ p[i]!.kids, F a < 2 ^ 26) ∧ g p[i]! + (p[i]!.kids.map F).sum ≤ F i) :
    ∀ m, m ≤ p.size → ∃ tot : Nat → Nat, ∀ i, i < m → tot i = g p[i]! + (p[i]!.kids.map tot).sum ∧ (F i < 2 ^ 26 → tot i ≤ F i)
  | 0, _ => ⟨fun _ => 0, fun _ h => absurd h (Nat.not_lt_zero _)⟩
  | m + 1, hm => by
    obtain ⟨tot, h⟩ := totals_exist hp g F hF m (by omega)
    let tot' : Nat → Nat := fun i => if i = m then g p[m]! + (p[m]!.kids.map tot).sum else tot i
    have same : ∀ i, i ≤ m → (p[i]!.kids.map tot').sum = (p[i]!.kids.map tot).sum := fun i hi => by
      congr 1
      refine List.map_congr_left fun a ha => ?_
      have := hp.kids i (by omega) a ha
      exact ite_eq_right (by omega)
    refine ⟨tot', fun i hi => ?_⟩
    rw [same i (by omega)]
    by_cases he : i = m
    · subst he
      refine ⟨ite_eq_left rfl, fun h1 => ?_⟩
      obtain ⟨h2, h3⟩ := hF i (by omega) h1
      have : ∀ l : List Nat, (∀ a ∈ l, tot a ≤ F a) → (l.map tot).sum ≤ (l.map F).sum := by
        intro l
        induction l with
        | nil => exact fun _ => Nat.le_refl _
        | cons a l ih => intro h; simp only [List.map_cons, List.sum_cons]; exact Nat.add_le_add (h a List.mem_cons_self) (ih fun b hb => h b (List.mem_cons_of_mem _ hb))
      have := this p[i]!.kids fun a ha => (h a (hp.kids i (by omega) a ha)).2 (h2 a ha)
      simp only [tot', ite_true]; omega
    · simp only [tot', ite_eq_right he]
      exact h i (by omega)

/-- The nodes of a pattern whose scope was found are one tree. -/
theorem scopePat_tree {env : Env} {p : Pat} {bound : Std.HashSet String} {off : Nat} {s s' : LoadSt FileSt} {r : Array PFacts × Array Cap × Std.HashSet String}
    (h : scopePat env p bound off s = .ok r s') : PatTree p := by
  unfold scopePat at h
  obtain ⟨_, _, h, _⟩ := bind_ok h
  unfold scopeMarks at h
  obtain ⟨⟨a, b⟩, _, _, h⟩ := bind_ok h
  dsimp only at h
  split at h
  · next hp => exact patOk_tree hp
  · cases h

/-- **What the named patterns of a pattern bring with them**, each use of them in it, is what the whole counts. -/
theorem names_entries {env : Env} {p : Pat} {bound bound' : Std.HashSet String} {off : Nat} {s s' : LoadSt FileSt} {facts : Array PFacts} {caps : Array Cap}
    (h : scopePat env p bound off s = .ok (facts, caps, bound') s') (hf : facts.back!.condEntries < 2 ^ 26) : (p.toList.map (nameEntries env)).sum ≤ facts.back!.condEntries := by
  have ht := scopePat_tree h
  unfold scopePat at h
  obtain ⟨⟨rep, opt⟩, _, _, h⟩ := bind_ok h
  have e : facts = _ := scopeGo_facts off rep opt p.toList 0 _ #[] bound _ _ _ h
  obtain ⟨k1, k2, k3⟩ := foldl_push (fun fs n => nodeFacts env fs n) p.toList (Array.mkEmpty p.size)
  rw [← e] at k1 k3
  have hsz : facts.size = p.size := by simpa using k1
  by_cases hp : 0 < p.size
  · have hF : ∀ i, i < p.size → facts[i]!.condEntries < 2 ^ 26 → (∀ a ∈ p[i]!.kids, facts[a]!.condEntries < 2 ^ 26) ∧
        nameEntries env p[i]! + (p[i]!.kids.map fun a => facts[a]!.condEntries).sum ≤ facts[i]!.condEntries := fun i hi h1 => by
      obtain ⟨ys, h2, h3⟩ := k3 i (by simpa using hi)
      rw [show (Array.mkEmpty p.size : Array PFacts).size = 0 from rfl, Nat.zero_add] at h2 h3
      have e1 : p.toList[i]! = p[i]! := by simp [hi]
      rw [e1] at h3
      have h4 : ∀ a ∈ p[i]!.kids, ys[a]! = facts[a]! := fun a ha => h2 a (ht.kids i hi a ha)
      rw [h3] at h1 ⊢
      obtain ⟨h5, h6⟩ := nodeFacts_entries env ys _ h1
      refine ⟨fun a ha => by rw [← h4 a ha]; exact h5 a ha, Nat.le_trans (Nat.le_of_eq ?_) h6⟩
      congr 2
      exact List.map_congr_left fun a ha => by rw [h4 a ha]
    obtain ⟨tot, h1⟩ := totals_exist ht (nameEntries env) (fun i => facts[i]!.condEntries) hF p.size (Nat.le_refl _)
    have h2 := ht.sum hp (nameEntries env) tot fun i hi => Nat.le_of_eq (h1 i hi).1.symm
    rw [back!_eq, hsz] at hf ⊢
    exact Nat.le_trans h2 ((h1 _ (by omega)).2 hf)
  · have : p.toList = [] := by
      have : p.toList.length = 0 := by rw [Array.length_toList]; omega
      exact List.eq_nil_of_length_eq_zero this
    rw [this]; exact Nat.zero_le _

end Haus.Compiled
