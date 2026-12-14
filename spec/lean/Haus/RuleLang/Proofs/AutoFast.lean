import Haus.RuleLang.Proofs.MaskedSearch
import Haus.RuleLang.Proofs.FollowTD
import Haus.RuleLang.Proofs.Auto
import Std.Data.HashSet

/-!
# The automaton, built faster (compiled code only)

`Core.auto` builds the edges top down (`Core.flw`) with `after(n)` lists
that keep repeats: `p*` puts `first(p)` in front of what follows the star,
so 127 stars nested around 256 alternatives give each position an
`after` list of `127 · 256` entries, and `groupFollow` sorts out 8 million
edges per pattern. The compiled code builds `Core.autoFast` instead
(`auto_eq_autoFast`, `@[csimp]`): the same automaton, with each `after`
list cut to its first occurrences (`dedupH`, a hash set) where it grows
(a sequence, a star), no `after` list computed for a part without
positions, and the shortcuts `"" p` and `p ""` share their parts' lists
instead of copying them. The theorems keep reading `Core.auto`.

The proof: `groupFollow` keeps, per source, the first occurrence of each
edge (`groupFollow_eq`, every target in range), so two edge lists whose
per-source lists have the same first occurrences (`EDEq`) give the same
table, and cutting an `after` list to its first occurrences changes no
per-source list's first occurrences (`flwF_spec`).
-/

namespace Haus.RuleLang
open Haus

/-! ## First occurrences -/

/-- The entries of `l` not in `acc` yet, each put in front of `acc` at its first occurrence. -/
def dd {α : Type} [BEq α] (acc : List α) : List α → List α
  | [] => acc
  | a :: l => if acc.contains a then dd acc l else dd (a :: acc) l

theorem dd_append {α : Type} [BEq α] (l2 : List α) : ∀ (acc l1 : List α), dd acc (l1 ++ l2) = dd (dd acc l1) l2
  | _, [] => rfl
  | acc, a :: l => by
    simp only [List.cons_append, dd]
    split
    · exact dd_append l2 acc l
    · exact dd_append l2 (a :: acc) l

theorem mem_dd {α : Type} [BEq α] [LawfulBEq α] (x : α) : ∀ (acc l : List α), x ∈ dd acc l ↔ x ∈ acc ∨ x ∈ l
  | acc, [] => by simp [dd]
  | acc, a :: l => by
    simp only [dd]
    split
    · next h =>
      rw [mem_dd x acc l]
      have := List.contains_iff_mem.mp h
      simp only [List.mem_cons]
      constructor
      · rintro (h | h)
        · exact .inl h
        · exact .inr (.inr h)
      · rintro (h | rfl | h)
        · exact .inl h
        · exact .inl this
        · exact .inr h
    · rw [mem_dd x (a :: acc) l]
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

/-- Entries equal to `a` change nothing once `f a` is in the accumulator. -/
theorem dd_filter_map {α β : Type} [BEq α] [LawfulBEq α] [BEq β] [LawfulBEq β] (f : α → β) (a : α) :
    ∀ (acc : List β) (l : List α), f a ∈ acc → dd acc ((l.filter fun b => !b == a).map f) = dd acc (l.map f)
  | _, [], _ => rfl
  | acc, b :: l, h => by
    by_cases hb : b = a
    · subst hb
      have hc : acc.contains (f b) = true := List.contains_iff_mem.mpr h
      simp only [List.filter_cons, beq_self_eq_true, Bool.not_true, Bool.false_eq_true, ite_false, List.map_cons,
        dd, hc, ite_true]
      exact dd_filter_map f b acc l h
    · have hba : (!b == a) = true := by simp [hb]
      simp only [List.filter_cons, hba, ite_true, List.map_cons, dd]
      split
      · exact dd_filter_map f a acc l h
      · exact dd_filter_map f a _ l (List.mem_cons_of_mem _ h)

/-- Cutting a list to its first occurrences, under any map, changes no `dd`. -/
theorem dd_eraseDups_map {α β : Type} [BEq α] [LawfulBEq α] [BEq β] [LawfulBEq β] (f : α → β) :
    ∀ (n : Nat) (l : List α), l.length ≤ n → ∀ acc : List β, dd acc (l.eraseDups.map f) = dd acc (l.map f)
  | _, [], _, _ => rfl
  | 0, _ :: _, hl, _ => absurd hl (by simp)
  | n + 1, a :: l, hl, acc => by
    rw [List.eraseDups_cons]
    simp only [List.map_cons, dd]
    have hlen : (l.filter fun b => !b == a).length ≤ n :=
      Nat.le_trans (List.length_filter_le _ _) (by simp at hl; omega)
    split
    · next h => rw [dd_eraseDups_map f n _ hlen acc, dd_filter_map f a acc l (List.contains_iff_mem.mp h)]
    · rw [dd_eraseDups_map f n _ hlen, dd_filter_map f a _ l List.mem_cons_self]

theorem loop_eq_dd {α : Type} [BEq α] [LawfulBEq α] :
    ∀ (l acc : List α), List.eraseDupsBy.loop (· == ·) l acc = (dd acc l).reverse
  | [], _ => rfl
  | a :: l, acc => by
    have hany : acc.any (fun b => a == b) = acc.contains a := by
      apply Bool.eq_iff_iff.mpr
      simp only [List.any_eq_true, beq_iff_eq, List.contains_iff_mem]
      constructor
      · rintro ⟨b, hb, rfl⟩; exact hb
      · intro h; exact ⟨a, h, rfl⟩
    simp only [List.eraseDupsBy.loop, dd, hany]
    cases acc.contains a
    · exact loop_eq_dd l (a :: acc)
    · exact loop_eq_dd l acc

theorem eraseDups_eq_dd {α : Type} [BEq α] [LawfulBEq α] (l : List α) : l.eraseDups = (dd [] l).reverse :=
  loop_eq_dd l []

/-- Two lists with the same first occurrences, after any accumulator. -/
def DEq {α : Type} [BEq α] (l l' : List α) : Prop := ∀ acc, dd acc l = dd acc l'

theorem DEq.refl {α : Type} [BEq α] (l : List α) : DEq l l := fun _ => rfl
theorem DEq.symm {α : Type} [BEq α] {l l' : List α} (h : DEq l l') : DEq l' l := fun acc => (h acc).symm
theorem DEq.trans {α : Type} [BEq α] {l1 l2 l3 : List α} (h1 : DEq l1 l2) (h2 : DEq l2 l3) : DEq l1 l3 :=
  fun acc => (h1 acc).trans (h2 acc)

theorem DEq.append {α : Type} [BEq α] {a a' b b' : List α} (ha : DEq a a') (hb : DEq b b') :
    DEq (a ++ b) (a' ++ b') := fun acc => by rw [dd_append, dd_append, ha acc, hb]

theorem DEq.eraseDups {α : Type} [BEq α] [LawfulBEq α] (l : List α) : DEq l.eraseDups l := fun acc => by
  have := dd_eraseDups_map id l.length l (Nat.le_refl _) acc
  simpa using this

theorem DEq.eraseDups_eq {α : Type} [BEq α] [LawfulBEq α] {l l' : List α} (h : DEq l l') :
    l.eraseDups = l'.eraseDups := by
  rw [eraseDups_eq_dd, eraseDups_eq_dd, h []]

theorem DEq.map {α β : Type} [BEq α] [LawfulBEq α] [BEq β] [LawfulBEq β] (f : α → β) {l l' : List α}
    (h : DEq l l') : DEq (l.map f) (l'.map f) := fun acc => by
  rw [← dd_eraseDups_map f l.length l (Nat.le_refl _), ← dd_eraseDups_map f l'.length l' (Nat.le_refl _),
    h.eraseDups_eq]

theorem DEq.mem {α : Type} [BEq α] [LawfulBEq α] {l l' : List α} (h : DEq l l') (x : α) : x ∈ l ↔ x ∈ l' := by
  have h1 := mem_dd x [] l
  have h2 := mem_dd x [] l'
  rw [h []] at h1
  simp only [List.not_mem_nil, false_or] at h1 h2
  exact h1.symm.trans h2

/-! ## First occurrences with a hash set -/

/-- `l.eraseDups` in linear time: the entries seen so far in a hash set. -/
def dedupH {α : Type} [BEq α] [Hashable α] (l : List α) : List α :=
  go l {} []
where
  go : List α → Std.HashSet α → List α → List α
    | [], _, acc => acc.reverse
    | a :: l, s, acc => if s.contains a then go l s acc else go l (s.insert a) (a :: acc)

theorem dedupH_go {α : Type} [BEq α] [LawfulBEq α] [Hashable α] [LawfulHashable α] :
    ∀ (l : List α) (s : Std.HashSet α) (acc : List α), (∀ x, s.contains x = acc.contains x) →
      dedupH.go l s acc = (dd acc l).reverse
  | [], _, _, _ => rfl
  | a :: l, s, acc, h => by
    simp only [dedupH.go, dd, h a]
    split
    · exact dedupH_go l s acc h
    · refine dedupH_go l _ _ fun x => ?_
      rw [Std.HashSet.contains_insert, h x]
      simp only [List.contains_cons]
      cases hx : (a == x) <;> cases hx' : (x == a) <;> simp_all [beq_iff_eq]

theorem dedupH_eq {α : Type} [BEq α] [LawfulBEq α] [Hashable α] [LawfulHashable α] (l : List α) :
    dedupH l = l.eraseDups := by
  rw [eraseDups_eq_dd]; exact dedupH_go l {} [] (fun x => by simp)

theorem DEq.dedupH {α : Type} [BEq α] [LawfulBEq α] [Hashable α] [LawfulHashable α] (l : List α) :
    DEq (dedupH l) l := by
  rw [dedupH_eq]; exact DEq.eraseDups l

/-! ## The edges per source -/

/-- The edges out of `p`, in order. -/
def srcOf (p : Nat) (es : List (Nat × Nat × List Nat)) : List (Nat × List Nat) :=
  es.filterMap fun e => if e.1 = p then some e.2 else none

/-- Edge lists with the same first occurrences per source. -/
def EDEq (es es' : List (Nat × Nat × List Nat)) : Prop := ∀ p, DEq (srcOf p es) (srcOf p es')

theorem srcOf_append (p : Nat) (a b : List (Nat × Nat × List Nat)) : srcOf p (a ++ b) = srcOf p a ++ srcOf p b := by
  simp [srcOf, List.filterMap_append]

theorem EDEq.append {a a' b b' : List (Nat × Nat × List Nat)} (ha : EDEq a a') (hb : EDEq b b') :
    EDEq (a ++ b) (a' ++ b') := fun p => by
  rw [srcOf_append, srcOf_append]; exact (ha p).append (hb p)

theorem srcOf_sym (i p : Nat) (aft : List (Nat × List Nat)) :
    srcOf p (aft.map fun (q, t) => (i, q, t)) = if i = p then aft else [] := by
  induction aft with
  | nil => simp [srcOf]
  | cons x aft ih =>
    simp only [srcOf, List.map_cons, List.filterMap_cons] at ih ⊢
    rw [ih]
    by_cases h : i = p <;> simp [h]

/-! ## `groupFollow`, per source -/

/-- `groupFollow`'s grouping step, written with projections. -/
def bucketStep (size : Nat) (acc : Array (List (Nat × List Nat))) (e : Nat × Nat × List Nat) :
    Array (List (Nat × List Nat)) :=
  if e.1 < size then acc.modify e.1 (e.2 :: ·) else acc

/-- `groupFollow`'s deduplication step, written with projections. -/
def keptStep (st : Array Bool × List (Nat × List Nat)) (x : Nat × List Nat) : Array Bool × List (Nat × List Nat) :=
  if x.2.isEmpty then
    if st.1.getD x.1 false then st else (st.1.set! x.1 true, x :: st.2)
  else if st.2.contains x then st else (st.1, x :: st.2)

theorem groupFollow_def (size : Nat) (es : List (Nat × Nat × List Nat)) :
    groupFollow size es = (es.foldl (bucketStep size) (Array.replicate size [])).map fun out =>
      (out.reverse.foldl keptStep (Array.replicate size false, [])).2.reverse := rfl

theorem foldl_bucketStep (size : Nat) : ∀ (es : List (Nat × Nat × List Nat)) (acc : Array (List (Nat × List Nat))),
    acc.size = size → (es.foldl (bucketStep size) acc).size = size ∧
      ∀ p, p < size → (es.foldl (bucketStep size) acc).getD p [] = (srcOf p es).reverse ++ acc.getD p []
  | [], acc, h => ⟨h, fun p _ => by simp [srcOf]⟩
  | e :: es, acc, h => by
    have hs : (bucketStep size acc e).size = size := by
      unfold bucketStep; split <;> simp [h]
    obtain ⟨ih1, ih2⟩ := foldl_bucketStep size es (bucketStep size acc e) hs
    refine ⟨ih1, fun p hp => ?_⟩
    simp only [List.foldl_cons]
    rw [ih2 p hp]
    simp only [srcOf, List.filterMap_cons]
    unfold bucketStep
    have hpa : p < acc.size := by omega
    by_cases he : e.1 = p
    · subst he
      simp only [hp, ite_true, Array.getD_eq_getD_getElem?, Array.getElem?_modify,
        Array.getElem?_eq_getElem hpa, Option.map_some, Option.getD_some, List.reverse_cons, List.append_assoc,
        List.singleton_append]
    · split <;> simp [he, Array.getD_eq_getD_getElem?, Array.getElem?_modify, Array.getElem?_eq_getElem hpa]

theorem foldl_keptStep (size : Nat) : ∀ (l : List (Nat × List Nat)) (seen : Array Bool) (kept : List (Nat × List Nat)),
    seen.size = size → (∀ q, q < size → seen.getD q false = kept.contains (q, [])) →
    (∀ q t, (q, t) ∈ l → t = [] → q < size) →
    (l.foldl keptStep (seen, kept)).2 = dd kept l
  | [], _, _, _, _, _ => rfl
  | (q, t) :: l, seen, kept, hs, hinv, hr => by
    have hr' : ∀ q t, (q, t) ∈ l → t = [] → q < size := fun q t h => hr q t (List.mem_cons_of_mem _ h)
    simp only [List.foldl_cons, dd]
    unfold keptStep
    simp only
    by_cases ht : t = []
    · subst ht
      have hq : q < size := hr q [] List.mem_cons_self rfl
      simp only [List.isEmpty_nil, ite_true, hinv q hq]
      split
      · exact foldl_keptStep size l seen kept hs hinv hr'
      · refine foldl_keptStep size l _ _ (by simp [hs]) (fun q' hq' => ?_) hr'
        simp only [Array.set!_eq_setIfInBounds, Array.getD_eq_getD_getElem?, Array.getElem?_setIfInBounds,
          List.contains_cons]
        by_cases hqq : q = q'
        · subst hqq; simp [hs, hq]
        · have := hinv q' hq'
          simp only [Array.getD_eq_getD_getElem?] at this
          simp [hqq, this, Ne.symm hqq]
    · have hte : t.isEmpty = false := by cases t <;> simp_all
      simp only [hte, Bool.false_eq_true, ite_false]
      split
      · exact foldl_keptStep size l seen kept hs hinv hr'
      · refine foldl_keptStep size l _ _ hs (fun q' hq' => ?_) hr'
        rw [hinv q' hq']
        simp [ht]

/-- **`groupFollow` keeps the first occurrences**, per source, when every untagged target is in range. -/
theorem groupFollow_getD (size : Nat) (es : List (Nat × Nat × List Nat))
    (hr : ∀ p q, (p, q, []) ∈ es → q < size) (p : Nat) (hp : p < size) :
    (groupFollow size es).getD p [] = (dd [] (srcOf p es)).reverse := by
  obtain ⟨h1, h2⟩ := foldl_bucketStep size es (Array.replicate size []) (by simp)
  rw [groupFollow_def]
  have hp' : p < (es.foldl (bucketStep size) (Array.replicate size [])).size := by omega
  simp only [Array.getD_eq_getD_getElem?, Array.getElem?_map, Array.getElem?_eq_getElem hp', Option.map_some,
    Option.getD_some]
  have := h2 p hp
  simp only [Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hp'] at this
  simp only [Option.getD_some] at this
  rw [this]
  simp only [Array.getElem?_replicate, hp, ite_true, Option.getD_some, List.append_nil, List.reverse_reverse]
  rw [foldl_keptStep size _ _ _ (by simp) (fun q hq => by simp [hq]) ?_]
  intro q t hm ht
  subst ht
  simp only [srcOf, List.mem_filterMap, Option.ite_none_right_eq_some, Option.some.injEq] at hm
  obtain ⟨⟨p', q', t'⟩, he, hep, heq⟩ := hm
  simp only [Prod.mk.injEq] at hep heq
  obtain ⟨rfl, rfl⟩ := heq
  exact hr _ _ he

theorem groupFollow_size (size : Nat) (es : List (Nat × Nat × List Nat)) : (groupFollow size es).size = size := by
  rw [groupFollow_def, Array.size_map]
  exact (foldl_bucketStep size es (Array.replicate size []) (by simp)).1

/-- **Edge lists with the same first occurrences per source give the same table.** -/
theorem groupFollow_congr (size : Nat) {es es' : List (Nat × Nat × List Nat)} (h : EDEq es es')
    (hr : ∀ p q t, (p, q, t) ∈ es → q < size) : groupFollow size es = groupFollow size es' := by
  have mem' : ∀ p q t, (p, q, t) ∈ es' → (p, q, t) ∈ es := by
    intro p q t hm
    have hs : (q, t) ∈ srcOf p es' := by
      simp only [srcOf, List.mem_filterMap, Option.ite_none_right_eq_some, Option.some.injEq]
      exact ⟨(p, q, t), hm, rfl, rfl⟩
    rw [← (h p).mem] at hs
    simp only [srcOf, List.mem_filterMap, Option.ite_none_right_eq_some, Option.some.injEq] at hs
    obtain ⟨⟨p', q', t'⟩, he, hep, heq⟩ := hs
    simp only at hep heq
    subst hep; cases heq
    exact he
  apply Array.ext
  · rw [groupFollow_size, groupFollow_size]
  · intro p hp1 hp2
    have e1 : (groupFollow size es).getD p [] = (groupFollow size es)[p] := by
      simp [Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hp1]
    have e2 : (groupFollow size es').getD p [] = (groupFollow size es')[p] := by
      simp [Array.getD_eq_getD_getElem?, Array.getElem?_eq_getElem hp2]
    have hps : p < size := by rw [groupFollow_size] at hp1; exact hp1
    rw [← e1, ← e2, groupFollow_getD size es (fun p q h => hr p q [] h) p hps,
      groupFollow_getD size es' (fun p q h => hr p q [] (mem' _ _ _ h)) p hps, h p []]

/-! ## The edges top down, cut to first occurrences -/

/-- Whether a core has a position. -/
def Core.hasSym : Core → Bool
  | .eps => false
  | .sym _ _ => true
  | .seq a b | .alt a b => a.hasSym || b.hasSym
  | .opt a | .star a | .tag _ a => a.hasSym

theorem followTD_noSym : ∀ (e : Core), e.hasSym = false → ∀ aft, e.followTD aft = []
  | .eps, _, _ => rfl
  | .sym _ _, h, _ => by simp [Core.hasSym] at h
  | .seq a b, h, aft => by
    simp only [Core.hasSym, Bool.or_eq_false_iff] at h
    simp [Core.followTD, followTD_noSym a h.1, followTD_noSym b h.2]
  | .alt a b, h, aft => by
    simp only [Core.hasSym, Bool.or_eq_false_iff] at h
    simp [Core.followTD, followTD_noSym a h.1, followTD_noSym b h.2]
  | .opt a, h, aft => by simp only [Core.hasSym] at h; simp [Core.followTD, followTD_noSym a h]
  | .star a, h, aft => by simp only [Core.hasSym] at h; simp [Core.followTD, followTD_noSym a h]
  | .tag _ a, h, aft => by simp only [Core.hasSym] at h; simp [Core.followTD, followTD_noSym a h]

/-- `first` of a sequence, sharing a part's list where the other reads only the empty text with no tag. -/
def seqFirst (A B : Gl) : List (Nat × List Nat) :=
  match A.empty with
  | [] => A.first
  | [[]] => if A.first.isEmpty then B.first else A.first ++ B.first
  | _ => A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t')

theorem map_nil_append (l : List (Nat × List Nat)) : (l.map fun (q, t') => (q, [] ++ t')) = l := by
  simp

theorem seqFirst_eq (A B : Gl) :
    seqFirst A B = A.first ++ A.empty.flatMap fun t => B.first.map fun (q, t') => (q, t ++ t') := by
  unfold seqFirst
  split
  · next h => simp [h]
  · next h =>
    rw [h]
    simp only [List.flatMap_cons, List.flatMap_nil, List.append_nil, map_nil_append]
    split
    · next h' => simp [List.isEmpty_iff.mp h']
    · rfl
  · rfl

/-- `last` of a sequence, sharing a part's list where the other reads only the empty text with no tag. -/
def seqLast (A B : Gl) : List (Nat × List Nat) :=
  match B.empty with
  | [] => B.last
  | [[]] => if B.last.isEmpty then A.last else B.last ++ A.last
  | _ => B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t')

theorem seqLast_eq (A B : Gl) :
    seqLast A B = B.last ++ A.last.flatMap fun (p, t) => B.empty.map fun t' => (p, t ++ t') := by
  unfold seqLast
  split
  · next h => simp [h]
  · next h =>
    rw [h]
    have : (A.last.flatMap fun (p, t) => [[]].map fun t' => (p, t ++ t')) = A.last := by simp
    rw [this]
    split
    · next h' => simp [List.isEmpty_iff.mp h']
    · rfl
  · rfl

/-- The pass of `Core.flw`, with `after` lists cut to their first occurrences, and whether there is a position. -/
def Core.flwF : Core → Gl × Bool × (List (Nat × List Nat) → List (Nat × Nat × List Nat) → List (Nat × Nat × List Nat))
  | .eps => (⟨[[]], [], [], []⟩, false, fun _ acc => acc)
  | .sym i _ => (⟨[], [(i, [])], [(i, [])], []⟩, true, fun aft acc => aft.map (fun (q, t) => (i, q, t)) ++ acc)
  | .seq a b =>
    let (A, ha, fa) := a.flwF
    let (B, hb, fb) := b.flwF
    (⟨A.empty.flatMap fun t => B.empty.map (t ++ ·), seqFirst A B, seqLast A B, []⟩, ha || hb,
     fun aft acc =>
       let acc := fb aft acc
       if ha then fa (if B.first.isEmpty && B.empty == [[]] then aft else dedupH (afterSeq B aft)) acc else acc)
  | .alt a b =>
    let (A, ha, fa) := a.flwF
    let (B, hb, fb) := b.flwF
    (⟨dedup (A.empty ++ B.empty), A.first ++ B.first, A.last ++ B.last, []⟩, ha || hb,
     fun aft acc => fa aft (fb aft acc))
  | .opt a =>
    let (A, ha, fa) := a.flwF
    ({ A with empty := dedup ([] :: A.empty) }, ha, fa)
  | .star a =>
    let (A, ha, fa) := a.flwF
    (⟨[[]], A.first, A.last, []⟩, ha,
     fun aft acc => fa (if A.first.isEmpty then aft else dedupH (A.first ++ aft)) acc)
  | .tag k a =>
    let (A, ha, fa) := a.flwF
    ({ empty := A.empty.map fun t => 2 * k :: t ++ [2 * k + 1]
       first := A.first.map fun (q, t) => (q, 2 * k :: t)
       last := A.last.map fun (p, t) => (p, t ++ [2 * k + 1])
       follow := [] }, ha, fun aft acc => fa (afterTag k aft) acc)

theorem afterSeq_congr (B : Gl) {aft aft' : List (Nat × List Nat)} (h : DEq aft aft') :
    DEq (afterSeq B aft) (afterSeq B aft') := by
  unfold afterSeq
  refine (DEq.refl _).append ?_
  induction B.empty with
  | nil => exact DEq.refl _
  | cons te l ih =>
    simp only [List.flatMap_cons]
    exact (h.map _).append ih

theorem afterSeq_triv (B : Gl) (h1 : B.first = []) (h2 : B.empty = [[]]) (aft : List (Nat × List Nat)) :
    afterSeq B aft = aft := by
  simp [afterSeq, h1, h2]

/-- **The pass, cut to first occurrences**: `fl`, whether there is a position, and per source the edges' first occurrences. -/
theorem flwF_spec : ∀ (e : Core), e.flwF.1 = e.fl ∧ e.flwF.2.1 = e.hasSym ∧
    ∀ aft aft' acc acc', DEq aft aft' → EDEq acc acc' → EDEq (e.followTD aft ++ acc) (e.flwF.2.2 aft' acc')
  | .eps => ⟨rfl, rfl, fun _ _ _ _ _ h => h⟩
  | .sym i _ => ⟨rfl, rfl, fun aft aft' acc acc' ha hacc => by
      refine EDEq.append (fun p => ?_) hacc
      simp only [Core.followTD, srcOf_sym]
      split
      · exact ha
      · exact DEq.refl _⟩
  | .seq a b => by
    obtain ⟨ha1, ha2, ha3⟩ := flwF_spec a
    obtain ⟨hb1, hb2, hb3⟩ := flwF_spec b
    refine ⟨?_, ?_, fun aft aft' acc acc' haft hacc => ?_⟩
    · simp only [Core.flwF, Core.fl, ha1, hb1, seqFirst_eq, seqLast_eq]
    · simp only [Core.flwF, Core.hasSym, ha2, hb2]
    · simp only [Core.flwF, Core.followTD, ha2, hb1, List.append_assoc]
      have hb := hb3 aft aft' acc acc' haft hacc
      cases hs : a.hasSym
      · simp only [Bool.false_eq_true, ite_false, followTD_noSym a hs, List.nil_append]
        exact hb
      · simp only [ite_true]
        refine ha3 _ _ _ _ ?_ hb
        refine (afterSeq_congr b.fl haft).trans ?_
        split
        · next hc =>
          simp only [Bool.and_eq_true, List.isEmpty_iff, beq_iff_eq] at hc
          rw [afterSeq_triv _ hc.1 hc.2]
          exact DEq.refl _
        · exact (DEq.dedupH _).symm
  | .alt a b => by
    obtain ⟨ha1, ha2, ha3⟩ := flwF_spec a
    obtain ⟨hb1, hb2, hb3⟩ := flwF_spec b
    refine ⟨?_, ?_, fun aft aft' acc acc' haft hacc => ?_⟩
    · simp only [Core.flwF, Core.fl, ha1, hb1]
    · simp only [Core.flwF, Core.hasSym, ha2, hb2]
    · simp only [Core.flwF, Core.followTD, List.append_assoc]
      exact ha3 _ _ _ _ haft (hb3 aft aft' acc acc' haft hacc)
  | .opt a => by
    obtain ⟨ha1, ha2, ha3⟩ := flwF_spec a
    refine ⟨?_, ?_, fun aft aft' acc acc' haft hacc => ?_⟩
    · simp only [Core.flwF, Core.fl, ha1]
    · simp only [Core.flwF, Core.hasSym, ha2]
    · simp only [Core.flwF, Core.followTD]
      exact ha3 _ _ _ _ haft hacc
  | .star a => by
    obtain ⟨ha1, ha2, ha3⟩ := flwF_spec a
    refine ⟨?_, ?_, fun aft aft' acc acc' haft hacc => ?_⟩
    · simp only [Core.flwF, Core.fl, ha1]
    · simp only [Core.flwF, Core.hasSym, ha2]
    · simp only [Core.flwF, Core.followTD, ha1]
      refine ha3 _ _ _ _ ?_ hacc
      split
      · next hc => rw [List.isEmpty_iff.mp hc]; exact haft
      · exact ((DEq.refl _).append haft).trans (DEq.dedupH _).symm
  | .tag k a => by
    obtain ⟨ha1, ha2, ha3⟩ := flwF_spec a
    refine ⟨?_, ?_, fun aft aft' acc acc' haft hacc => ?_⟩
    · simp only [Core.flwF, Core.fl, ha1]
    · simp only [Core.flwF, Core.hasSym, ha2]
    · simp only [Core.flwF, Core.followTD]
      exact ha3 _ _ _ _ (haft.map _) hacc

/-! ## The automaton -/

/-- `Core.auto`, with the edges from `Core.flwF`. -/
def Core.autoFast (e : Core) : Auto :=
  let (e, size) := e.number 0
  let (g, _, edges) := e.flwF
  { size
    sets := e.sets.toArray
    empty := g.empty
    first := g.first
    follow := groupFollow size (edges [] [])
    last := g.last.foldl (fun (acc : Array (List (List Nat))) (p, t) =>
      if p < size then acc.modify p fun ts => if ts.contains t then ts else ts ++ [t] else acc)
      (Array.replicate size []) }

/-- The edges of a numbered pattern lead to positions in range. -/
theorem flw_targets_lt (e : Core) (p q : Nat) (t : List Nat) (h : (p, q, t) ∈ (e.number 0).1.flw.2 [] []) :
    q < (e.number 0).2 := by
  rw [mem_flw_nil] at h
  have := ((glushkov_positions _).2.2 p q t h).2
  rw [number_positions, List.mem_range'] at this
  rw [number_snd]
  omega

@[csimp] theorem auto_eq_autoFast : @Core.auto = @Core.autoFast := by
  funext e
  have ht := flw_targets_lt e
  rcases hn : e.number 0 with ⟨e', size⟩
  rw [hn] at ht
  obtain ⟨h1, -, h3⟩ := flwF_spec e'
  have h2 := flw_snd e' [] []
  have h0 := flw_fst e'
  rcases hw : e'.flw with ⟨g, edges⟩
  rcases hF : e'.flwF with ⟨g', b, edges'⟩
  rw [hw] at h0 h2 ht
  rw [hF] at h1 h3
  simp only at h0 h1 h2 h3 ht
  have hg : g = g' := by rw [h0, h1]
  subst hg
  simp only [Core.auto, Core.autoFast, hn, hw, hF]
  congr 1
  refine groupFollow_congr _ ?_ ht
  have := h3 [] [] [] [] (DEq.refl _) (fun _ => DEq.refl _)
  rw [List.append_nil] at this
  rw [h2, List.append_nil]
  exact this

/-! ## Patterns without positions or tags

`(""*255)*255 ""*253` expands to 65,278 nodes and no position; a schema may
use it 256 times. Its automaton is the one of `""` (`auto_plain`), which
loading takes without numbering or walking the nodes again. -/

/-- No position and no tag inside. -/
def Core.plainB : Core → Bool
  | .eps => true
  | .sym _ _ | .tag _ _ => false
  | .seq a b | .alt a b => a.plainB && b.plainB
  | .opt a | .star a => a.plainB

/-- The automaton of `""`. -/
def plainAuto : Auto := ⟨0, #[], [[]], [], #[], #[]⟩

theorem plain_number : ∀ (e : Core) (n : Nat), e.plainB = true → e.number n = (e, n)
  | .eps, _, _ => rfl
  | .sym _ _, _, h | .tag _ _, _, h => by simp [Core.plainB] at h
  | .seq a b, n, h | .alt a b, n, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    simp [Core.number, plain_number a n h.1, plain_number b n h.2]
  | .opt a, n, h | .star a, n, h => by
    simp only [Core.plainB] at h
    simp [Core.number, plain_number a n h]

theorem plain_fl : ∀ (e : Core), e.plainB = true → e.fl = ⟨[[]], [], [], []⟩
  | .eps, _ => rfl
  | .sym _ _, h | .tag _ _, h => by simp [Core.plainB] at h
  | .seq a b, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    simp [Core.fl, plain_fl a h.1, plain_fl b h.2]
  | .alt a b, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    simp [Core.fl, plain_fl a h.1, plain_fl b h.2, dedup, List.eraseDups_cons]
  | .opt a, h => by
    simp only [Core.plainB] at h
    simp [Core.fl, plain_fl a h, dedup, List.eraseDups_cons]
  | .star a, h => by
    simp only [Core.plainB] at h
    simp [Core.fl, plain_fl a h]

theorem plain_sets : ∀ (e : Core), e.plainB = true → e.sets = []
  | .eps, _ => rfl
  | .sym _ _, h | .tag _ _, h => by simp [Core.plainB] at h
  | .seq a b, h | .alt a b, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    simp [Core.sets, plain_sets a h.1, plain_sets b h.2]
  | .opt a, h | .star a, h => by
    simp only [Core.plainB] at h
    simp [Core.sets, plain_sets a h]

theorem plain_hasSym : ∀ (e : Core), e.plainB = true → e.hasSym = false
  | .eps, _ => rfl
  | .sym _ _, h | .tag _ _, h => by simp [Core.plainB] at h
  | .seq a b, h | .alt a b, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    simp [Core.hasSym, plain_hasSym a h.1, plain_hasSym b h.2]
  | .opt a, h | .star a, h => by
    simp only [Core.plainB] at h
    simp [Core.hasSym, plain_hasSym a h]

/-- **A pattern without positions or tags has the automaton of `""`.** -/
theorem auto_plain (e : Core) (h : e.plainB = true) : e.auto = plainAuto := by
  have h2 := flw_snd e [] []
  have h0 := flw_fst e
  rw [followTD_noSym e (plain_hasSym e h)] at h2
  rw [plain_fl e h] at h0
  unfold Core.auto
  rw [plain_number e 0 h]
  simp [h0, h2, plain_sets e h, plainAuto, groupFollow]

theorem starsUntaggedB_plain : ∀ (e : Core), e.plainB = true → e.starsUntaggedB = true ∧ e.untaggedB = true
  | .eps, _ => ⟨rfl, rfl⟩
  | .sym _ _, h | .tag _ _, h => by simp [Core.plainB] at h
  | .seq a b, h | .alt a b, h => by
    simp only [Core.plainB, Bool.and_eq_true] at h
    have := starsUntaggedB_plain a h.1
    have := starsUntaggedB_plain b h.2
    simp_all [Core.starsUntaggedB, Core.untaggedB]
  | .opt a, h | .star a, h => by
    simp only [Core.plainB] at h
    have := starsUntaggedB_plain a h
    simp_all [Core.starsUntaggedB, Core.untaggedB]

theorem ambiguityCheck_plain (e : Core) (h : e.plainB = true) : e.ambiguityCheck = plainAuto.masked := by
  unfold Core.ambiguityCheck
  rw [(starsUntaggedB_plain e h).1, auto_plain e h]
  simp [Core.setsOkB, plain_sets e h]

end Haus.RuleLang
