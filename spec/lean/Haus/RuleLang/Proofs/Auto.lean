import Haus.RuleLang.Proofs.FollowTD

/-!
# The automaton `Core.auto` builds is Glushkov's

`Core.auto` numbers the positions from 0 (`Core.number`), computes
Glushkov's sets and stores them for matching: the edges grouped by source,
each once (`groupFollow`), and the final tag sequences per position. This
file shows that nothing is lost or added on the way: as relations, the
stored edges are Glushkov's edges (`auto_edges`), so the paths of the
stored automaton are the readings of the numbered pattern (`reads_iff_auto`).

Numbering changes nothing a rule author can see: the texts a pattern
accepts (`accepts_numbered`), and whether tags stand under a star.
-/

namespace Haus.RuleLang
open Haus

/-! ## Numbering -/

/-- The pattern with its positions numbered from 0, as the automaton reads it. -/
def Core.numbered (e : Core) : Core := (e.number 0).1

/-- A pattern with every position number set to 0: what numbering doesn't change. -/
def Core.erase : Core → Core
  | .eps => .eps
  | .sym _ s => .sym 0 s
  | .seq a b => .seq a.erase b.erase
  | .alt a b => .alt a.erase b.erase
  | .opt a => .opt a.erase
  | .star a => .star a.erase
  | .tag k a => .tag k a.erase

/-- An event with its position forgotten. -/
def Ev.erase : Ev → Ev
  | .chr _ c => .chr 0 c
  | .tg t => .tg t

theorem number_snd : ∀ (e : Core) (n : Nat), (e.number n).2 = n + e.sets.length
  | .eps, n => by simp [Core.number, Core.sets]
  | .sym _ _, n => by simp [Core.number, Core.sets]
  | .seq a b, n => by
    simp only [Core.number, Core.sets, List.length_append]
    rw [number_snd b, number_snd a]; omega
  | .alt a b, n => by
    simp only [Core.number, Core.sets, List.length_append]
    rw [number_snd b, number_snd a]; omega
  | .opt a, n | .star a, n | .tag _ a, n => by simp only [Core.number, Core.sets]; exact number_snd a n

theorem number_sets : ∀ (e : Core) (n : Nat), (e.number n).1.sets = e.sets
  | .eps, _ | .sym _ _, _ => rfl
  | .seq a b, n | .alt a b, n => by simp only [Core.number, Core.sets]; rw [number_sets a, number_sets b]
  | .opt a, n | .star a, n | .tag _ a, n => by simp only [Core.number, Core.sets]; exact number_sets a n

theorem number_positions : ∀ (e : Core) (n : Nat), (e.number n).1.positions = List.range' n e.sets.length
  | .eps, _ => rfl
  | .sym _ _, _ => rfl
  | .seq a b, n | .alt a b, n => by
    simp only [Core.number, Core.positions, Core.sets, List.length_append]
    rw [number_positions a, number_positions b, number_snd a, List.range'_append_1]
  | .opt a, n | .star a, n | .tag _ a, n => by simp only [Core.number, Core.positions, Core.sets]; exact number_positions a n

theorem number_setsAt : ∀ (e : Core) (n : Nat) (σ : Nat → CharSet),
    (∀ i, i < e.sets.length → σ (n + i) = e.sets.getD i []) → (e.number n).1.SetsAt σ
  | .eps, _, _, _ => trivial
  | .sym _ s, n, σ, h => by simpa [Core.number, Core.SetsAt, Core.sets] using h 0 (by simp [Core.sets])
  | .seq a b, n, σ, h | .alt a b, n, σ, h => by
    simp only [Core.number, Core.SetsAt]
    refine ⟨number_setsAt a n σ fun i hi => ?_, number_setsAt b _ σ fun i hi => ?_⟩
    · rw [h i (by simp [Core.sets]; omega)]
      simp [Core.sets, List.getElem?_append_left hi]
    · rw [number_snd a, Nat.add_assoc, h _ (by simp [Core.sets]; omega)]
      simp [Core.sets, List.getElem?_append_right]
  | .opt a, n, σ, h | .star a, n, σ, h | .tag _ a, n, σ, h => by
    simp only [Core.number, Core.SetsAt]; exact number_setsAt a n σ h

theorem number_erase : ∀ (e : Core) (n : Nat), (e.number n).1.erase = e.erase
  | .eps, _ | .sym _ _, _ => rfl
  | .seq a b, n | .alt a b, n => by simp only [Core.number, Core.erase]; rw [number_erase a, number_erase b]
  | .opt a, n | .star a, n | .tag _ a, n => by simp only [Core.number, Core.erase]; rw [number_erase a]

theorem erase_untagged : ∀ {e e' : Core}, e.erase = e'.erase → (e.Untagged ↔ e'.Untagged)
  | .eps, .eps, _ | .sym _ _, .sym _ _, _ => Iff.rfl
  | .seq a b, .seq a' b', h | .alt a b, .alt a' b', h => by
    simp only [Core.erase, Core.seq.injEq, Core.alt.injEq] at h
    simp only [Core.Untagged, erase_untagged h.1, erase_untagged h.2]
  | .opt a, .opt a', h | .star a, .star a', h => by
    simp only [Core.erase, Core.opt.injEq, Core.star.injEq] at h
    simp only [Core.Untagged, erase_untagged h]
  | .tag _ _, .tag _ _, _ => Iff.rfl
  | .eps, .sym _ _, h | .eps, .seq _ _, h | .eps, .alt _ _, h | .eps, .opt _, h | .eps, .star _, h
  | .eps, .tag _ _, h | .sym _ _, .eps, h | .sym _ _, .seq _ _, h | .sym _ _, .alt _ _, h
  | .sym _ _, .opt _, h | .sym _ _, .star _, h | .sym _ _, .tag _ _, h | .seq _ _, .eps, h
  | .seq _ _, .sym _ _, h | .seq _ _, .alt _ _, h | .seq _ _, .opt _, h | .seq _ _, .star _, h
  | .seq _ _, .tag _ _, h | .alt _ _, .eps, h | .alt _ _, .sym _ _, h | .alt _ _, .seq _ _, h
  | .alt _ _, .opt _, h | .alt _ _, .star _, h | .alt _ _, .tag _ _, h | .opt _, .eps, h
  | .opt _, .sym _ _, h | .opt _, .seq _ _, h | .opt _, .alt _ _, h | .opt _, .star _, h
  | .opt _, .tag _ _, h | .star _, .eps, h | .star _, .sym _ _, h | .star _, .seq _ _, h
  | .star _, .alt _ _, h | .star _, .opt _, h | .star _, .tag _ _, h | .tag _ _, .eps, h
  | .tag _ _, .sym _ _, h | .tag _ _, .seq _ _, h | .tag _ _, .alt _ _, h | .tag _ _, .opt _, h
  | .tag _ _, .star _, h => by simp [Core.erase] at h

theorem erase_starsUntagged : ∀ {e e' : Core}, e.erase = e'.erase → (e.StarsUntagged ↔ e'.StarsUntagged)
  | .eps, .eps, _ | .sym _ _, .sym _ _, _ => Iff.rfl
  | .seq a b, .seq a' b', h | .alt a b, .alt a' b', h => by
    simp only [Core.erase, Core.seq.injEq, Core.alt.injEq] at h
    simp only [Core.StarsUntagged, erase_starsUntagged h.1, erase_starsUntagged h.2]
  | .opt a, .opt a', h => by
    simp only [Core.erase, Core.opt.injEq] at h
    simp only [Core.StarsUntagged, erase_starsUntagged h]
  | .star a, .star a', h => by
    simp only [Core.erase, Core.star.injEq] at h
    simp only [Core.StarsUntagged, erase_untagged h]
  | .tag k a, .tag k' a', h => by
    simp only [Core.erase, Core.tag.injEq] at h
    simp only [Core.StarsUntagged, erase_starsUntagged h.2]
  | .eps, .sym _ _, h | .eps, .seq _ _, h | .eps, .alt _ _, h | .eps, .opt _, h | .eps, .star _, h
  | .eps, .tag _ _, h | .sym _ _, .eps, h | .sym _ _, .seq _ _, h | .sym _ _, .alt _ _, h
  | .sym _ _, .opt _, h | .sym _ _, .star _, h | .sym _ _, .tag _ _, h | .seq _ _, .eps, h
  | .seq _ _, .sym _ _, h | .seq _ _, .alt _ _, h | .seq _ _, .opt _, h | .seq _ _, .star _, h
  | .seq _ _, .tag _ _, h | .alt _ _, .eps, h | .alt _ _, .sym _ _, h | .alt _ _, .seq _ _, h
  | .alt _ _, .opt _, h | .alt _ _, .star _, h | .alt _ _, .tag _ _, h | .opt _, .eps, h
  | .opt _, .sym _ _, h | .opt _, .seq _ _, h | .opt _, .alt _ _, h | .opt _, .star _, h
  | .opt _, .tag _ _, h | .star _, .eps, h | .star _, .sym _ _, h | .star _, .seq _ _, h
  | .star _, .alt _ _, h | .star _, .opt _, h | .star _, .tag _ _, h | .tag _ _, .eps, h
  | .tag _ _, .sym _ _, h | .tag _ _, .seq _ _, h | .tag _ _, .alt _ _, h | .tag _ _, .opt _, h
  | .tag _ _, .star _, h => by simp [Core.erase] at h

/-- Two patterns that differ only in their position numbers read the same event lists, positions aside. -/
theorem reads_erase {e : Core} {u : List Ev} (h : Reads e u) :
    ∀ {e'}, e.erase = e'.erase → ∃ u', Reads e' u' ∧ u'.map Ev.erase = u.map Ev.erase := by
  induction h with
  | eps => intro e' he; cases e' <;> simp [Core.erase] at he; exact ⟨[], .eps, rfl⟩
  | @sym i s c hc =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    rename_i j s'; subst he
    exact ⟨[.chr j c], .sym hc, rfl⟩
  | seq _ _ iha ihb =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨u₁, h₁, e₁⟩ := iha he.1
    obtain ⟨u₂, h₂, e₂⟩ := ihb he.2
    exact ⟨u₁ ++ u₂, .seq h₁ h₂, by simp [e₁, e₂]⟩
  | altL _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨u', h', e'⟩ := ih he.1; exact ⟨u', .altL h', e'⟩
  | altR _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨u', h', e'⟩ := ih he.2; exact ⟨u', .altR h', e'⟩
  | none => intro e' he; cases e' <;> simp [Core.erase] at he; exact ⟨[], .none, rfl⟩
  | some _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨u', h', e'⟩ := ih he; exact ⟨u', .some h', e'⟩
  | stop => intro e' he; cases e' <;> simp [Core.erase] at he; exact ⟨[], .stop, rfl⟩
  | @more a _ _ _ _ iha ihb =>
    intro e' he
    cases e' with
    | star a' =>
      have he' : a.erase = a'.erase := by simpa [Core.erase] using he
      obtain ⟨u₁, h₁, e₁⟩ := iha he'
      obtain ⟨u₂, h₂, e₂⟩ := ihb he
      exact ⟨u₁ ++ u₂, .more h₁ h₂, by simp [e₁, e₂]⟩
    | _ => simp [Core.erase] at he
  | tag _ ih =>
    intro e' he; cases e' <;> simp [Core.erase] at he
    obtain ⟨rfl, he2⟩ := he
    obtain ⟨u', h', e'⟩ := ih he2
    exact ⟨_, .tag h', by simp [e']⟩

theorem text_map_erase : ∀ (u : List Ev), Ev.text (u.map Ev.erase) = Ev.text u
  | [] => rfl
  | .chr _ _ :: u => by simp [Ev.erase, Ev.text, text_map_erase u]
  | .tg _ :: u => by simp [Ev.erase, Ev.text, text_map_erase u]

theorem accepts_erase {e e' : Core} (he : e.erase = e'.erase) (w : List Char) : Accepts e w → Accepts e' w := by
  rintro ⟨u, hu, rfl⟩
  obtain ⟨u', hu', hm⟩ := reads_erase hu he
  exact ⟨u', hu', by rw [← text_map_erase u', hm, text_map_erase]⟩

/-- Numbering the positions changes no text a pattern accepts. -/
theorem accepts_numbered (e : Core) (w : List Char) : Accepts e.numbered w ↔ Accepts e w :=
  ⟨accepts_erase (number_erase e 0) w, accepts_erase (number_erase e 0).symm w⟩

theorem starsUntagged_numbered (e : Core) : e.numbered.StarsUntagged ↔ e.StarsUntagged :=
  erase_starsUntagged (number_erase e 0)

/-! ## The stored edges -/

/-- The automaton as relations (`Auto.out`, `Auto.finals` and `Auto.sets`). -/
def Auto.edges (A : Auto) : Edges where
  out s q t := (q, t) ∈ A.out s
  fin s t := t ∈ A.finals s
  ok q c := (A.sets.getD q []).mem c = true

/-- Paths depend only on the relations. -/
theorem Path.congr {E E' : Edges} (hout : ∀ s q t, E.out s q t ↔ E'.out s q t)
    (hfin : ∀ s t, E.fin s t ↔ E'.fin s t) (hok : ∀ q c, E.ok q c ↔ E'.ok q c) :
    ∀ {s u}, Path E s u → Path E' s u := by
  intro s u h
  induction h with
  | fin hf => exact .fin ((hfin _ _).mp hf)
  | step ho hk _ ih => exact .step ((hout _ _ _).mp ho) ((hok _ _).mp hk) ih

/-- Adding entries per source, each with `f`: the entries of each source in range. -/
theorem foldl_modify_mem {β : Type} (size : Nat) (f : β → List β → List β)
    (hf : ∀ x ys y, y ∈ f x ys ↔ y = x ∨ y ∈ ys) :
    ∀ (es : List (Nat × β)) (acc : Array (List β)), acc.size = size →
      let r := es.foldl (fun acc (p, x) => if p < size then acc.modify p (f x) else acc) acc
      r.size = size ∧ ∀ p y, y ∈ r[p]?.getD [] ↔ y ∈ acc[p]?.getD [] ∨ (p < size ∧ (p, y) ∈ es)
  | [], acc, h => by simp [h]
  | (p, x) :: es, acc, h => by
    simp only [List.foldl_cons]
    split
    · next hp =>
      have h' : (acc.modify p (f x)).size = size := by simp [h]
      obtain ⟨hs, hm⟩ := foldl_modify_mem size f hf es _ h'
      refine ⟨hs, fun p' y => ?_⟩
      rw [hm, Array.getElem?_modify]
      by_cases hpp : p = p'
      · subst hpp
        have : acc[p]? = some acc[p] := Array.getElem?_eq_getElem (by omega)
        simp [this, hf, List.mem_cons, Prod.mk.injEq]
        constructor
        · rintro ((rfl | h) | ⟨_, h⟩)
          · exact .inr ⟨hp, .inl rfl⟩
          · exact .inl h
          · exact .inr ⟨hp, .inr h⟩
        · rintro (h | ⟨_, rfl | h⟩)
          · exact .inl (.inr h)
          · exact .inl (.inl rfl)
          · exact .inr ⟨hp, h⟩
      · simp [hpp, List.mem_cons, Prod.mk.injEq, Ne.symm hpp]
    · next hp =>
      obtain ⟨hs, hm⟩ := foldl_modify_mem size f hf es acc h
      refine ⟨hs, fun p' y => ?_⟩
      rw [hm]
      simp only [List.mem_cons, Prod.mk.injEq]
      constructor
      · rintro (h | ⟨h1, h2⟩)
        · exact .inl h
        · exact .inr ⟨h1, .inr h2⟩
      · rintro (h | ⟨h1, ⟨rfl, rfl⟩ | h2⟩)
        · exact .inl h
        · exact absurd h1 hp
        · exact .inr ⟨h1, h2⟩

/-- The deduplication in `groupFollow` keeps every edge (once). -/
theorem dedupEdges_mem (f : Array Bool × List (Nat × List Nat) → Nat × List Nat → Array Bool × List (Nat × List Nat))
    (hf : ∀ seen kept q t, f (seen, kept) (q, t) =
      if t.isEmpty then
        if seen.getD q false then (seen, kept) else (seen.set! q true, (q, t) :: kept)
      else if kept.contains (q, t) then (seen, kept) else (seen, (q, t) :: kept)) :
    ∀ (out : List (Nat × List Nat)) (seen : Array Bool) (kept : List (Nat × List Nat)),
      (∀ q, seen.getD q false = true → (q, []) ∈ kept) →
      ∀ x, x ∈ (out.foldl f (seen, kept)).2 ↔ x ∈ kept ∨ x ∈ out
  | [], _, _, _, x => by simp
  | (q, t) :: out, seen, kept, hs, x => by
    simp only [List.foldl_cons]
    rw [hf]
    split
    · next ht =>
      have ht : t = [] := List.isEmpty_iff.mp ht
      subst ht
      split
      · next hq =>
        rw [dedupEdges_mem f hf out seen kept hs x]
        have := hs q hq
        simp only [List.mem_cons]
        constructor
        · rintro (h | h)
          · exact .inl h
          · exact .inr (.inr h)
        · rintro (h | rfl | h)
          · exact .inl h
          · exact .inl this
          · exact .inr h
      · next hq =>
        rw [dedupEdges_mem f hf out _ _ ?_ x]
        · simp only [List.mem_cons]
          constructor
          · rintro ((rfl | h) | h)
            · exact .inr (.inl rfl)
            · exact .inl h
            · exact .inr (.inr h)
          · rintro (h | rfl | h)
            · exact .inl (.inr h)
            · exact .inl (.inl rfl)
            · exact .inr h
        · intro q' h'
          simp only [Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds] at h'
          by_cases hqq : q = q'
          · subst hqq; exact List.mem_cons_self ..
          · simp only [hqq, ite_false] at h'
            exact List.mem_cons_of_mem _ (hs q' (by simpa using h'))
    · split
      · next hc =>
        rw [dedupEdges_mem f hf out seen kept hs x]
        have := List.contains_iff_mem.mp hc
        simp only [List.mem_cons]
        constructor
        · rintro (h | h)
          · exact .inl h
          · exact .inr (.inr h)
        · rintro (h | rfl | h)
          · exact .inl h
          · exact .inl this
          · exact .inr h
      · rw [dedupEdges_mem f hf out seen _ (fun q' h' => List.mem_cons_of_mem _ (hs q' h')) x]
        simp only [List.mem_cons]
        constructor
        · rintro ((rfl | h) | h)
          · exact .inr (.inl rfl)
          · exact .inl h
          · exact .inr (.inr h)
        · rintro (h | rfl | h)
          · exact .inl (.inr h)
          · exact .inl (.inl rfl)
          · exact .inr h

/-- `groupFollow` keeps exactly the edges whose source is in range. -/
theorem mem_groupFollow (size : Nat) (es : List (Nat × Nat × List Nat)) (p q : Nat) (t : List Nat) :
    (q, t) ∈ (groupFollow size es).getD p [] ↔ p < size ∧ (p, q, t) ∈ es := by
  have key := foldl_modify_mem size (fun x ys => x :: ys) (fun _ _ _ => List.mem_cons) es
    (Array.replicate size []) (by simp)
  simp only at key
  obtain ⟨hs, hm⟩ := key
  have hm' := hm p (q, t)
  simp only [Array.getElem?_replicate] at hm'
  simp only [groupFollow, Array.getD_eq_getD_getElem?, Array.getElem?_map]
  generalize hB : List.foldl _ (Array.replicate size []) es = B at hs hm'
  by_cases hp : p < size
  · have : B[p]? = some B[p] := Array.getElem?_eq_getElem (by omega)
    simp only [this, Option.map_some, Option.getD_some, List.mem_reverse]
    rw [this] at hm'
    simp only [Option.getD_some, hp, ite_true, List.not_mem_nil, false_or, true_and] at hm'
    rw [dedupEdges_mem _ ?hf _ _ [] ?hs (q, t)]
    · simp [hm', hp]
    case hf => intros; simp [Array.getD_eq_getD_getElem?]
    case hs =>
      intro q h
      simp only [Array.getD_eq_getD_getElem?, Array.getElem?_replicate] at h
      split at h <;> simp at h
  · have : B[p]? = none := Array.getElem?_eq_none (by omega)
    simp [this, hp]

/-- The final tag sequences, stored per position, are Glushkov's `last` in range. -/
theorem mem_lastTable (size : Nat) (ls : List (Nat × List Nat)) (p : Nat) (t : List Nat) :
    t ∈ (ls.foldl (fun (acc : Array (List (List Nat))) (p, t) =>
      if p < size then acc.modify p fun ts => if ts.contains t then ts else ts ++ [t] else acc)
      (Array.replicate size [])).getD p [] ↔ p < size ∧ (p, t) ∈ ls := by
  have key := foldl_modify_mem size (fun t ts => if ts.contains t then ts else ts ++ [t])
    (fun x ys y => by
      split
      · next h => have := List.contains_iff_mem.mp h; constructor
                  · exact .inr
                  · rintro (rfl | h'); exact this; exact h'
      · simp [or_comm]) ls (Array.replicate size []) (by simp)
  simp only at key
  obtain ⟨_, hm⟩ := key
  rw [Array.getD_eq_getD_getElem?, hm]
  by_cases hp : p < size <;> simp [hp]

/-! ## The theorem -/

theorem auto_size (e : Core) : e.auto.size = e.sets.length := by
  show (e.number 0).2 = _; rw [number_snd]; simp

/--
The stored automaton has Glushkov's edges, final sequences and sets, with
the positions numbered from 0.
-/
theorem auto_edges (e : Core) :
    (∀ s q t, e.auto.edges.out s q t ↔ (Gl.edges (fun i => e.sets.getD i []) (glushkov e.numbered)).out s q t) ∧
    (∀ s t, e.auto.edges.fin s t ↔ (Gl.edges (fun i => e.sets.getD i []) (glushkov e.numbered)).fin s t) ∧
    (∀ q c, e.auto.edges.ok q c ↔ (Gl.edges (fun i => e.sets.getD i []) (glushkov e.numbered)).ok q c) := by
  obtain ⟨_, la, wa⟩ := glushkov_positions e.numbered
  have hpos : e.numbered.positions = List.range' 0 e.sets.length := number_positions e 0
  have inRange : ∀ p, p ∈ e.numbered.positions → p < e.sets.length := by
    intro p hp; rw [hpos, List.mem_range'] at hp; omega
  refine ⟨fun s q t => ?_, fun s t => ?_, fun q c => ?_⟩
  · cases s with
    | none =>
      show (q, t) ∈ ((e.number 0).1.flw).1.first ↔ _
      rw [flw_fst, fl_first]; exact Iff.rfl
    | some p =>
      show (q, t) ∈ (groupFollow (e.number 0).2 (((e.number 0).1.flw).2 [] [])).getD p [] ↔ _
      rw [mem_groupFollow, number_snd, mem_flw_nil]
      simp only [Gl.edges, Nat.zero_add]
      exact ⟨fun h => h.2, fun h => ⟨inRange _ (wa _ _ _ h).1, h⟩⟩
  · cases s with
    | none =>
      show t ∈ ((e.number 0).1.flw).1.empty ↔ _
      rw [flw_fst, fl_empty]; exact Iff.rfl
    | some p =>
      show t ∈ (List.foldl _ (Array.replicate (e.number 0).2 []) ((e.number 0).1.flw).1.last).getD p [] ↔ _
      rw [mem_lastTable, number_snd, flw_fst, fl_last]
      simp only [Gl.edges, Nat.zero_add]
      exact ⟨fun h => h.2, fun h => ⟨inRange _ (la _ _ h), h⟩⟩
  · show ((e.number 0).1.sets.toArray.getD q []).mem c = true ↔ _
    rw [number_sets]
    simp [Gl.edges, Array.getD_eq_getD_getElem?, List.getD_eq_getElem?_getD]

/--
**The stored automaton reads what the pattern reads.** For a pattern with no
tag inside a repetition (as loading builds every pattern), the event lists
of its numbered form are exactly the paths of `e.auto`.
-/
theorem reads_iff_auto (e : Core) (hst : e.StarsUntagged) (u : List Ev) :
    Reads e.numbered u ↔ Path e.auto.edges none u := by
  obtain ⟨ho, hf, hk⟩ := auto_edges e
  have hnd : e.numbered.positions.Nodup := by rw [Core.numbered, number_positions]; exact List.nodup_range'
  have hsets : e.numbered.SetsAt (fun i => e.sets.getD i []) :=
    number_setsAt e 0 _ (fun i _ => by simp)
  rw [reads_iff_path e.numbered hnd hsets ((starsUntagged_numbered e).mpr hst) u]
  exact ⟨Path.congr (fun s q t => (ho s q t).symm) (fun s t => (hf s t).symm) (fun q c => (hk q c).symm),
    Path.congr ho hf hk⟩

end Haus.RuleLang
