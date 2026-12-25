import Haus.Compiled.Proofs.Counts
import Haus.Compiled.Proofs.Matching

/-!
# The core that is built reads what the expansion of rules.md §5.5 reads

`buildPat` doesn't write the expansion as §5.5 does: a sequence is a
balanced tree, copies are halved, parts that read only the empty text are
left out. `Spec.node` writes it as §5.5 does, node by node: a sequence one
part after the other, `p*n..m` as `n` copies and nested options, `p*n..` as
`n` copies and `p*`. The two have the same readings, position for position
and tag for tag (`Same`, `buildPat_same`). Ambiguity, the texts accepted and
the captures are defined by the readings, so what `patAuto` decides and
what `Matcher.run` answers hold for the expansion as §5.5 writes it
(`patAuto_expansion`, `run_expansion`).
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- As many positions, and the same readings, wherever the numbers of the positions start. -/
def Same (a b : Core) : Prop := a.sets.length = b.sets.length ∧ ∀ n u, Reads (a.number n).1 u ↔ Reads (b.number n).1 u

theorem Same.refl (a : Core) : Same a a := ⟨rfl, fun _ _ => Iff.rfl⟩
theorem Same.symm {a b : Core} (h : Same a b) : Same b a := ⟨h.1.symm, fun n u => (h.2 n u).symm⟩
theorem Same.trans {a b c : Core} (h : Same a b) (h' : Same b c) : Same a c :=
  ⟨h.1.trans h'.1, fun n u => (h.2 n u).trans (h'.2 n u)⟩

/-! ## What reads what -/

theorem reads_eps {u : List Ev} : Reads .eps u ↔ u = [] :=
  ⟨fun h => by cases h; rfl, fun h => h ▸ .eps⟩

theorem reads_seq {a b : Core} {u : List Ev} : Reads (.seq a b) u ↔ ∃ v w, Reads a v ∧ Reads b w ∧ u = v ++ w :=
  ⟨fun h => by cases h with | seq h1 h2 => exact ⟨_, _, h1, h2, rfl⟩, fun ⟨_, _, h1, h2, h⟩ => h ▸ .seq h1 h2⟩

theorem reads_alt {a b : Core} {u : List Ev} : Reads (.alt a b) u ↔ Reads a u ∨ Reads b u :=
  ⟨fun h => by cases h with | altL h => exact .inl h | altR h => exact .inr h, fun h => h.elim .altL .altR⟩

theorem reads_opt {a : Core} {u : List Ev} : Reads (.opt a) u ↔ u = [] ∨ Reads a u :=
  ⟨fun h => by cases h with | none => exact .inl rfl | some h => exact .inr h, fun h => h.elim (fun h => h ▸ .none) .some⟩

theorem reads_tag {k : Nat} {a : Core} {u : List Ev} :
    Reads (.tag k a) u ↔ ∃ v, Reads a v ∧ u = .tg (2 * k) :: v ++ [.tg (2 * k + 1)] :=
  ⟨fun h => by cases h with | tag h => exact ⟨_, h, rfl⟩, fun ⟨_, h1, h⟩ => h ▸ .tag h1⟩

theorem reads_star_mono {a b : Core} (h : ∀ u, Reads a u → Reads b u) {u : List Ev} (hu : Reads (.star a) u) :
    Reads (.star b) u := by
  generalize he : Core.star a = e at hu
  induction hu with
  | stop => exact .stop
  | more h1 _ _ ih => cases he; exact .more (h _ h1) (ih rfl)
  | _ => cases he

/-! ## Parts can be exchanged -/

theorem number_fst_seq (a b : Core) (n : Nat) :
    ((Core.seq a b).number n).1 = .seq (a.number n).1 (b.number (n + a.sets.length)).1 := by
  simp only [Core.number, number_snd]
theorem number_fst_alt (a b : Core) (n : Nat) :
    ((Core.alt a b).number n).1 = .alt (a.number n).1 (b.number (n + a.sets.length)).1 := by
  simp only [Core.number, number_snd]

theorem Same.seq {a a' b b' : Core} (ha : Same a a') (hb : Same b b') : Same (.seq a b) (.seq a' b') := by
  refine ⟨by simp [Core.sets, ha.1, hb.1], fun n u => ?_⟩
  simp only [number_fst_seq, reads_seq, ha.2, hb.2, ha.1]
theorem Same.alt {a a' b b' : Core} (ha : Same a a') (hb : Same b b') : Same (.alt a b) (.alt a' b') := by
  refine ⟨by simp [Core.sets, ha.1, hb.1], fun n u => ?_⟩
  simp only [number_fst_alt, reads_alt, ha.2, hb.2, ha.1]
theorem Same.opt {a a' : Core} (ha : Same a a') : Same (.opt a) (.opt a') :=
  ⟨ha.1, fun n u => by simp only [Core.number, reads_opt, ha.2]⟩
theorem Same.star {a a' : Core} (ha : Same a a') : Same (.star a) (.star a') :=
  ⟨ha.1, fun n _ => ⟨reads_star_mono fun v => (ha.2 n v).mp, reads_star_mono fun v => (ha.2 n v).mpr⟩⟩
theorem Same.tag {a a' : Core} (k : Nat) (ha : Same a a') : Same (.tag k a) (.tag k a') :=
  ⟨ha.1, fun n u => by simp only [Core.number, reads_tag, ha.2]⟩

theorem same_eps_seq (b : Core) : Same (.seq .eps b) b := by
  refine ⟨by simp [Core.sets], fun n u => ?_⟩
  rw [number_fst_seq]
  simp only [reads_seq, Core.number, reads_eps, Core.sets, List.length_nil, Nat.add_zero]
  exact ⟨fun ⟨_, _, h1, h2, h⟩ => by rw [h, h1]; exact h2, fun h => ⟨[], u, rfl, h, rfl⟩⟩
theorem same_seq_eps (a : Core) : Same (.seq a .eps) a := by
  refine ⟨by simp [Core.sets], fun n u => ?_⟩
  rw [number_fst_seq]
  simp only [reads_seq, Core.number, reads_eps]
  exact ⟨fun ⟨v, _, h1, h2, h⟩ => by rw [h, h2, List.append_nil]; exact h1, fun h => ⟨u, [], h, rfl, by simp⟩⟩
theorem same_seq_assoc (a b c : Core) : Same (.seq (.seq a b) c) (.seq a (.seq b c)) := by
  refine ⟨by simp [Core.sets], fun n u => ?_⟩
  simp only [number_fst_seq, reads_seq, Core.sets, List.length_append, Nat.add_assoc]
  constructor
  · rintro ⟨_, w, ⟨v1, v2, h1, h2, rfl⟩, h3, rfl⟩; exact ⟨v1, _, h1, ⟨v2, w, h2, h3, rfl⟩, by simp⟩
  · rintro ⟨v1, _, h1, ⟨v2, w, h2, h3, rfl⟩, rfl⟩; exact ⟨_, w, ⟨v1, v2, h1, h2, rfl⟩, h3, by simp⟩
theorem same_alt_assoc (a b c : Core) : Same (.alt (.alt a b) c) (.alt a (.alt b c)) := by
  refine ⟨by simp [Core.sets], fun n u => ?_⟩
  simp only [number_fst_alt, reads_alt, Core.sets, List.length_append, Nat.add_assoc, or_assoc]
theorem same_alt_eps : Same (.alt .eps .eps) .eps :=
  ⟨rfl, fun n u => by rw [number_fst_alt]; simp [reads_alt, Core.number]⟩
theorem same_opt_eps : Same (.opt .eps) .eps :=
  ⟨rfl, fun n u => by simp [Core.number, reads_opt, reads_eps]⟩
theorem same_star_eps : Same (.star .eps) .eps := by
  refine ⟨rfl, fun n u => ⟨fun h => ?_, fun h => ?_⟩⟩
  · generalize he : ((Core.star .eps).number n).1 = e at h
    simp only [Core.number] at he
    show Reads .eps u
    induction h with
    | stop => exact .eps
    | more h1 _ _ ih =>
      cases he
      cases h1
      exact ih rfl
    | _ => cases he
  · rw [reads_eps.mp h]; exact .stop

/-! ## The expansion as rules.md §5.5 writes it -/

namespace Spec

/-- `p q …`: one part after the other. -/
def seqs : List Core → Core
  | [] => .eps
  | c :: cs => .seq c (seqs cs)

/-- `p | q | …`. -/
def alts : List Core → Core
  | [] => .eps
  | [c] => c
  | c :: cs => .alt c (alts cs)

/-- "`m − n` copies nested in options, so that a text has one reading: `p*0..2` is `(p (p)?)?`". -/
def nested (p : Core) : Nat → Core
  | 0 => .eps
  | n + 1 => .opt (.seq p (nested p n))

/-- `p*n..m`, and `p*n..`: "`n` copies, followed by `p*`". -/
def count (p : Core) (lo : Nat) : Option Nat → Core
  | some hi => .seq (seqs (List.replicate lo p)) (nested p (hi - lo))
  | none => .seq (seqs (List.replicate lo p)) (.star p)

/--
The expansion of a node, from those of the nodes before it; `t` is the
number of the next tag. A named pattern is its body's core (with a tag
around it if it has conditions), as it was built at its definition; the
theorem below was true of it there.
-/
def node (env : Env) (cores : Array Core) (t : Nat) : PNode → Core
  | .lit s => seqs (s.toList.map fun c => .sym 0 [(c.toNat, c.toNat)])
  | .range a b => .sym 0 [(runOf a b).getD (0, 0)]
  | .name n => match env.find? n with
    | some (.chars s _ _) => .sym 0 s
    | some (.pat q) => if t == 0 then env.pats[q]!.core else shiftTags t env.pats[q]!.core
    | none => .eps
  | .group a => cores[a]!
  | .opt a => .opt cores[a]!
  | .star a => .star cores[a]!
  | .count a lo hi => count cores[a]! lo hi
  | .seq as => seqs (as.toList.map fun a => cores[a]!)
  | .alt as => alts (as.toList.map fun a => cores[a]!)
  | .cap _ a _ => .tag t cores[a]!

/-- The tags a node takes: one for a capture, those of a named pattern for a use of it. -/
def tags (env : Env) : PNode → Nat
  | .name n => match env.find? n with
    | some (.pat q) => env.pats[q]!.facts.tags
    | _ => 0
  | .cap _ _ _ => 1
  | _ => 0

/-- The expansions of the nodes from `ns` on. -/
def go (env : Env) : List PNode → Array Core → Nat → Array Core
  | [], cores, _ => cores
  | n :: ns, cores, t => go env ns (cores.push (node env cores t n)) (t + tags env n)

/-- The expansion of a pattern (rules.md §5.5), its tags numbered from `first`. -/
def expansion (env : Env) (p : Pat) (first : Nat) : Core := (go env p.toList #[] first).back!

end Spec

/-! ## What is built is the same -/

theorem same_seqC (a b : Core) : Same (seqC a b) (.seq a b) := by
  unfold seqC
  split
  · exact (same_eps_seq _).symm
  · exact (same_seq_eps _).symm
  · exact .refl _
theorem same_optC (a : Core) : Same (optC a) (.opt a) := by
  unfold optC
  split
  · exact same_opt_eps.symm
  · exact .refl _
theorem same_starC (a : Core) : Same (starC a) (.star a) := by
  unfold starC
  split
  · exact same_star_eps.symm
  · exact .refl _

theorem same_seqs_append : ∀ (l l' : List Core), Same (.seq (Spec.seqs l) (Spec.seqs l')) (Spec.seqs (l ++ l'))
  | [], _ => same_eps_seq _
  | c :: l, l' => (same_seq_assoc _ _ _).trans ((Same.refl c).seq (same_seqs_append l l'))

theorem same_alts_append : ∀ (l l' : List Core), l ≠ [] → l' ≠ [] → Same (.alt (Spec.alts l) (Spec.alts l')) (Spec.alts (l ++ l'))
  | [], _, h, _ => absurd rfl h
  | [c], [], _, h => absurd rfl h
  | [c], c' :: l', _, _ => .refl _
  | c :: d :: l, l', _, h => (same_alt_assoc _ _ _).trans ((Same.refl c).alt (same_alts_append (d :: l) l' (by simp) h))

theorem same_seqs_congr : ∀ {l l' : List Core}, l.length = l'.length → (∀ i : Nat, Same (l[i]?.getD .eps) (l'[i]?.getD .eps)) →
    Same (Spec.seqs l) (Spec.seqs l')
  | [], [], _, _ => .refl _
  | c :: l, c' :: l', hl, h => (show Same c c' by simpa using h 0).seq
      (same_seqs_congr (by simpa using hl) fun i => by simpa using h (i + 1))
  | [], _ :: _, hl, _ | _ :: _, [], hl, _ => by simp at hl

theorem same_alts_congr : ∀ {l l' : List Core}, l.length = l'.length → (∀ i : Nat, Same (l[i]?.getD .eps) (l'[i]?.getD .eps)) →
    Same (Spec.alts l) (Spec.alts l')
  | [], [], _, _ => .refl _
  | [c], [c'], _, h => show Same c c' by simpa using h 0
  | c :: d :: l, c' :: d' :: l', hl, h => (show Same c c' by simpa using h 0).alt
      (same_alts_congr (l := d :: l) (l' := d' :: l') (by simpa using hl) fun i => by simpa using h (i + 1))
  | [], _ :: _, hl, _ | _ :: _, [], hl, _ => by simp at hl
  | [_], _ :: _ :: _, hl, _ | _ :: _ :: _, [_], hl, _ => by simp at hl

theorem same_seqTree (cs : Array Core) : ∀ (f lo hi : Nat), hi - lo ≤ f →
    Same (seqTree cs f lo hi) (Spec.seqs ((List.range' lo (hi - lo)).map fun i => cs[i]!))
  | 0, lo, hi, hf => by
    have : hi - lo = 0 := by omega
    rw [this]; exact .refl _
  | f + 1, lo, hi, hf => by
    unfold seqTree
    by_cases h1 : hi ≤ lo
    · have : hi - lo = 0 := by omega
      simp only [h1, ite_true, this]; exact .refl _
    · simp only [h1, ite_false, beq_iff_eq]
      by_cases h2 : hi = lo + 1
      · subst h2
        simp only [ite_true, Nat.add_sub_cancel_left]
        exact (same_seq_eps _).symm
      · simp only [h2, ite_false]
        have hm1 : lo < (lo + hi) / 2 := by omega
        have hm2 : (lo + hi) / 2 < hi := by omega
        generalize (lo + hi) / 2 = mid at hm1 hm2
        have hsplit : List.range' lo (hi - lo) = List.range' lo (mid - lo) ++ List.range' mid (hi - mid) := by
          have := List.range'_append_1 (s := lo) (m := mid - lo) (n := hi - mid)
          rw [show lo + (mid - lo) = mid by omega] at this
          rw [this]; congr 1; omega
        rw [hsplit, List.map_append]
        exact (same_seqC _ _).trans (((same_seqTree cs f lo mid (by omega)).seq (same_seqTree cs f mid hi (by omega))).trans
          (same_seqs_append _ _))

theorem same_altTree (cs : Array Core) : ∀ (f lo hi : Nat), lo < hi → hi - lo ≤ f →
    Same (altTree cs f lo hi) (Spec.alts ((List.range' lo (hi - lo)).map fun i => cs[i]!))
  | 0, lo, hi, hlo, hf => by omega
  | f + 1, lo, hi, hlo, hf => by
    unfold altTree
    by_cases h1 : hi ≤ lo + 1
    · obtain rfl : hi = lo + 1 := by omega
      simp only [Nat.le_refl, ite_true, Nat.add_sub_cancel_left]
      exact .refl _
    · simp only [h1, ite_false]
      have hm1 : lo < (lo + hi) / 2 := by omega
      have hm2 : (lo + hi) / 2 < hi := by omega
      generalize (lo + hi) / 2 = mid at hm1 hm2
      have hsplit : List.range' lo (hi - lo) = List.range' lo (mid - lo) ++ List.range' mid (hi - mid) := by
        have := List.range'_append_1 (s := lo) (m := mid - lo) (n := hi - mid)
        rw [show lo + (mid - lo) = mid by omega] at this
        rw [this]; congr 1; omega
      rw [hsplit, List.map_append]
      have hab := ((same_altTree cs f lo mid hm1 (by omega)).alt (same_altTree cs f mid hi hm2 (by omega))).trans
        (same_alts_append _ _ (by simp; omega) (by simp; omega))
      split
      · next h h' => rw [h, h'] at hab; exact same_alt_eps.symm.trans hab
      · exact hab

theorem same_copiesC (p : Core) : ∀ (f n : Nat), n ≤ f → Same (copiesC p f n) (Spec.seqs (List.replicate n p))
  | 0, n, h => by obtain rfl : n = 0 := by omega
                  exact .refl _
  | f + 1, n, h => by
    unfold copiesC
    simp only [beq_iff_eq]
    by_cases h0 : n = 0
    · subst h0; exact .refl _
    · by_cases h1 : n = 1
      · subst h1; exact (same_seq_eps _).symm
      · simp only [h0, h1, ite_false]
        have ih := same_copiesC p f (n / 2) (by omega)
        have two : Same (seqC (copiesC p f (n / 2)) (copiesC p f (n / 2))) (Spec.seqs (List.replicate (n / 2 + n / 2) p)) := by
          rw [← List.replicate_append_replicate]
          exact (same_seqC _ _).trans ((ih.seq ih).trans (same_seqs_append _ _))
        split
        · next hodd =>
          have : List.replicate n p = List.replicate (n / 2 + n / 2) p ++ [p] := by
            rw [← List.replicate_succ']; congr 1; omega
          rw [this]
          exact (same_seqC _ _).trans ((two.seq (same_seq_eps p).symm).trans (same_seqs_append _ [p]))
        · have : n = n / 2 + n / 2 := by omega
          rw [← this] at two; exact two

theorem same_upToC (p : Core) : ∀ n, Same (upToC p n) (Spec.nested p n)
  | 0 => .refl _
  | 1 => (same_optC p).trans (same_seq_eps p).symm.opt
  | n + 2 => (same_optC _).trans ((same_seqC _ _).trans ((Same.refl p).seq (same_upToC p (n + 1)))).opt

theorem same_seqs_eps : ∀ n, Same (Spec.seqs (List.replicate n .eps)) .eps
  | 0 => .refl _
  | n + 1 => (same_eps_seq _).trans (same_seqs_eps n)
theorem same_nested_eps : ∀ n, Same (Spec.nested .eps n) .eps
  | 0 => .refl _
  | n + 1 => ((same_eps_seq _).trans (same_nested_eps n)).opt.trans same_opt_eps

theorem same_countC (p : Core) (lo : Nat) (hi : Option Nat) : Same (countC p lo hi) (Spec.count p lo hi) := by
  by_cases hp : p = .eps
  · subst hp
    cases hi with
    | some hi => exact (((same_seqs_eps lo).seq (same_nested_eps _)).trans (same_eps_seq _)).symm
    | none => exact (((same_seqs_eps lo).seq same_star_eps).trans (same_eps_seq _)).symm
  · rw [countC_eq p lo hi hp]
    cases hi with
    | some hi => exact (same_seqC _ _).trans ((same_copiesC p lo lo (Nat.le_refl _)).seq (same_upToC p _))
    | none => exact (same_seqC _ _).trans ((same_copiesC p lo lo (Nat.le_refl _)).seq (same_starC p))

theorem Same.replicate {p p' : Core} (h : Same p p') : ∀ n, Same (Spec.seqs (List.replicate n p)) (Spec.seqs (List.replicate n p'))
  | 0 => .refl _
  | n + 1 => h.seq (Same.replicate h n)
theorem Same.nested {p p' : Core} (h : Same p p') : ∀ n, Same (Spec.nested p n) (Spec.nested p' n)
  | 0 => .refl _
  | n + 1 => (h.seq (Same.nested h n)).opt
theorem Same.count {p p' : Core} (h : Same p p') (lo : Nat) (hi : Option Nat) : Same (Spec.count p lo hi) (Spec.count p' lo hi) := by
  cases hi with
  | some hi => exact (h.replicate lo).seq (h.nested _)
  | none => exact (h.replicate lo).seq h.star

theorem range'_get!' (cs : Array Core) : ((List.range' 0 (cs.size - 0)).map fun i => cs[i]!) = cs.toList := by
  apply List.ext_getElem (by simp)
  intro i h1 h2
  simp only [List.length_map, List.length_range'] at h1
  simp only [List.getElem_map, List.getElem_range', Array.getElem_toList]
  rw [getElem!_pos cs _ (by omega)]
  congr 1; omega

theorem same_seqsC (cs : Array Core) : Same (seqsC cs) (Spec.seqs cs.toList) := by
  have := same_seqTree cs cs.size 0 cs.size (by omega)
  rwa [range'_get!'] at this
theorem same_altsC (cs : Array Core) : Same (altsC cs) (Spec.alts cs.toList) := by
  by_cases h : cs.size = 0
  · have : cs = #[] := Array.eq_empty_of_size_eq_zero h
    subst this; exact .refl _
  · have := same_altTree cs cs.size 0 cs.size (by omega) (by omega)
    rwa [range'_get!'] at this

/-- The nodes so far, built and as §5.5 writes them. -/
def SameAll (cs cs' : Array Core) : Prop := cs.size = cs'.size ∧ ∀ j : Nat, Same cs[j]! cs'[j]!

theorem SameAll.push {cs cs' : Array Core} (h : SameAll cs cs') {c c' : Core} (hc : Same c c') : SameAll (cs.push c) (cs'.push c') := by
  refine ⟨by simp [h.1], fun j => ?_⟩
  rw [get!_push, get!_push, h.1]
  split
  · exact hc
  · exact h.2 j

theorem parts_same {cs cs' : Array Core} (h : SameAll cs cs') (as : List Nat) (i : Nat) :
    Same ((as.map fun a => cs[a]!)[i]?.getD .eps) ((as.map fun a => cs'[a]!)[i]?.getD .eps) := by
  simp only [List.getElem?_map]
  cases as[i]? with
  | none => exact .refl _
  | some a => exact h.2 a

theorem nodeCore_same (env : Env) {cs cs' : Array Core} (h : SameAll cs cs') (t : Nat) (n : PNode) :
    Same (nodeCore env cs t n) (Spec.node env cs' t n) := by
  cases n with
  | lit s =>
    have := same_seqsC (s.toList.toArray.map fun c => Core.sym 0 [(c.toNat, c.toNat)])
    simpa [nodeCore, Spec.node, litC] using this
  | range a b => exact .refl _
  | name n =>
    simp only [nodeCore, Spec.node]
    cases env.find? n with
    | none => exact .refl _
    | some e => cases e <;> exact .refl _
  | group a => exact h.2 a
  | opt a => exact (same_optC _).trans (h.2 a).opt
  | star a => exact (same_starC _).trans (h.2 a).star
  | cap x a r => exact (h.2 a).tag t
  | count a lo hi => exact (same_countC _ lo hi).trans ((h.2 a).count lo hi)
  | seq as =>
    refine (same_seqsC _).trans ?_
    rw [Array.toList_map]
    exact same_seqs_congr (by simp) (parts_same h as.toList)
  | alt as =>
    refine (same_altsC _).trans ?_
    rw [Array.toList_map]
    exact same_alts_congr (by simp) (parts_same h as.toList)

theorem buildNode_next {env : Env} {ranges : Array (Option (Int × Int))} {next : Nat} {checks : Array PCheck} {caps : Array Nat}
    {n : PNode} {s s' : LoadSt FileSt} {r : Nat × Array PCheck × Array Nat}
    (h : buildNode env ranges next checks caps n s = .ok r s') : r.1 = next + Spec.tags env n := by
  cases n with
  | lit s =>
    obtain ⟨_, _, _, h⟩ := bind_ok h
    obtain ⟨rfl, -⟩ := pure_ok h; rfl
  | name n =>
    simp only [buildNode] at h
    simp only [Spec.tags]
    cases hf : env.find? n with
    | none => simp only [hf] at h; obtain ⟨rfl, -⟩ := pure_ok h; rfl
    | some e => cases e with
      | chars => simp only [hf] at h; obtain ⟨rfl, -⟩ := pure_ok h; rfl
      | pat q =>
        simp only [hf] at h
        obtain ⟨_, _, _, h⟩ := bind_ok h
        obtain ⟨rfl, -⟩ := pure_ok h; rfl
  | cap x a r => obtain ⟨rfl, -⟩ := pure_ok h; rfl
  | _ => obtain ⟨rfl, -⟩ := pure_ok h; rfl

theorem buildGo_same {env : Env} (ranges : Array (Option (Int × Int))) :
    ∀ (ns : List PNode) (cs cs' : Array Core) (next : Nat) (checks : Array PCheck) (caps : Array Nat)
      (s s' : LoadSt FileSt) (B : Built), SameAll cs cs' → buildPat.go env ranges ns cs next checks caps s = .ok B s' →
      Same B.core (Spec.go env ns cs' next).back!
  | [], cs, cs', _, _, _, _, _, _, h, hr => by
    obtain ⟨rfl, -⟩ := pure_ok hr
    simp only [Spec.go, back!_eq, ← h.1]
    exact h.2 _
  | n :: ns, cs, cs', next, checks, caps, s, s', B, h, hr => by
    unfold buildPat.go at hr
    obtain ⟨_, t, _, hr⟩ := bind_ok hr
    obtain ⟨⟨next', checks', caps'⟩, t', h1, hr⟩ := bind_ok hr
    have hn := buildNode_next h1
    simp only at hn
    subst hn
    exact buildGo_same ranges ns _ _ _ checks' caps' _ _ B (h.push (nodeCore_same env h next n)) hr

/--
**The core `buildPat` builds has the readings of the expansion of rules.md
§5.5**: the same positions, characters and tags in the same order, for every
pattern, whether it loads or not.
-/
theorem buildPat_same {env : Env} {p : Pat} {ranges : Array (Option (Int × Int))} {first : Nat} {s s' : LoadSt FileSt}
    {B : Built} (h : buildPat env p ranges first s = .ok B s') : Same B.core (Spec.expansion env p first) := by
  refine buildGo_same ranges p.toList _ #[] first #[] #[] _ _ B ⟨rfl, fun j => ?_⟩ h
  exact .refl _

theorem Same.unambiguous {a b : Core} (h : Same a b) : Unambiguous a.numbered ↔ Unambiguous b.numbered := by
  constructor <;> intro hu u v h1 h2
  · exact hu u v ((h.2 0 u).mpr h1) ((h.2 0 v).mpr h2)
  · exact hu u v ((h.2 0 u).mp h1) ((h.2 0 v).mp h2)

/-- **A pattern that loads is unambiguous as rules.md §5.5 says**, on the expansion as §5.5 writes it. -/
theorem patAuto_expansion {env : Env} {p : Pat} {ranges : Array (Option (Int × Int))} {first : Nat} {s s' : LoadSt FileSt}
    {B : Built} (hB : buildPat env p ranges first s = .ok B s') {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w)) :
    Unambiguous (Spec.expansion env p first).numbered :=
  (buildPat_same hB).unambiguous.mp (patAuto_loads h).unambiguous

/--
**Matching answers for the expansion** (rules.md §5.5): the matcher accepts
a text exactly when the expansion as §5.5 writes it has a reading of it, and
the offsets it gives are those of that one reading.
-/
theorem run_expansion {env : Env} {p : Pat} {ranges : Array (Option (Int × Int))} {first : Nat} {s s' : LoadSt FileSt}
    {B : Built} (hB : buildPat env p ranges first s = .ok B s') {A : Auto} {w : Nat} (h : patAuto B = .ok (A, w))
    (t : List Char) (cs : Caps) :
    ((Matcher.make A B.tags).run t).1 = some cs ↔
      ∃ u, Reads (Spec.expansion env p first).numbered u ∧ Ev.text u = t ∧ cs = capsOf B.tags u := by
  have hs := buildPat_same hB
  constructor
  · intro hr
    obtain ⟨u, hu, ht⟩ := (accepts_numbered B.core t).mpr ((run_accepts h t).mp (by rw [hr]; simp))
    exact ⟨u, (hs.2 0 u).mp hu, ht, run_captures_eq h t cs hr u hu ht⟩
  · rintro ⟨u, hu, ht, rfl⟩
    have hu' := (hs.2 0 u).mpr hu
    cases hr : ((Matcher.make A B.tags).run t).1 with
    | none => exact absurd hr ((run_accepts h t).mpr ((accepts_numbered B.core t).mp ⟨u, hu', ht⟩))
    | some cs => rw [run_captures_eq h t cs hr u hu' ht]

end Haus.Compiled
