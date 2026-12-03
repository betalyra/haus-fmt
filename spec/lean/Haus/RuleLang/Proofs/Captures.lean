import Haus.RuleLang.Proofs.Match
import Haus.RuleLang.Enum

/-!
# Captures are well-defined

When the pattern is unambiguous, the capture offsets `run` reports are
those of the one reading of the text (draft, "Meaning": the captures are
read from the one path that accepts `s`), whichever path `Auto.step` kept
at each position. `capsOf` (from `Haus.RuleLang.Enum`, the build-time
enumeration) is the meaning: each tag's offset in the reading.
-/

namespace Haus.RuleLang
open Haus

/-- The tags a pattern can cross, by number. -/
def Core.tagList : Core → List Nat
  | .eps | .sym _ _ => []
  | .seq a b | .alt a b => a.tagList ++ b.tagList
  | .opt a | .star a => a.tagList
  | .tag k a => k :: a.tagList

/-- The tag events a pattern can cross, in order. -/
def Core.tagEvents : Core → List Nat
  | .eps | .sym _ _ => []
  | .seq a b | .alt a b => a.tagEvents ++ b.tagEvents
  | .opt a | .star a => a.tagEvents
  | .tag k a => 2 * k :: a.tagEvents ++ [2 * k + 1]

/-- The tags of an event list. -/
def Ev.tgs : List Ev → List Nat
  | [] => []
  | .chr _ _ :: u => Ev.tgs u
  | .tg t :: u => t :: Ev.tgs u

@[simp] theorem Ev.tgs_append : ∀ (u v : List Ev), Ev.tgs (u ++ v) = Ev.tgs u ++ Ev.tgs v
  | [], _ => rfl
  | .chr _ _ :: u, v => by simp [Ev.tgs, Ev.tgs_append u v]
  | .tg _ :: u, v => by simp [Ev.tgs, Ev.tgs_append u v]

theorem Ev.mem_tgs : ∀ {u : List Ev} {j : Nat}, j ∈ Ev.tgs u ↔ Ev.tg j ∈ u
  | [], _ => by simp [Ev.tgs]
  | .chr _ _ :: u, j => by simp [Ev.tgs, Ev.mem_tgs (u := u)]
  | .tg t :: u, j => by simp [Ev.tgs, Ev.mem_tgs (u := u), eq_comm]

theorem tagList_erase : ∀ (e : Core), e.erase.tagList = e.tagList
  | .eps | .sym _ _ => rfl
  | .seq a b | .alt a b => by simp [Core.erase, Core.tagList, tagList_erase a, tagList_erase b]
  | .opt a | .star a => by simp [Core.erase, Core.tagList, tagList_erase a]
  | .tag _ a => by simp [Core.erase, Core.tagList, tagList_erase a]

theorem tagList_numbered (e : Core) : e.numbered.tagList = e.tagList := by
  rw [← tagList_erase, Core.numbered, number_erase, tagList_erase]

theorem reads_untagged {e : Core} {u : List Ev} (h : Reads e u) (he : e.Untagged) : Ev.tgs u = [] := by
  induction h with
  | eps | none | stop => rfl
  | sym => rfl
  | seq _ _ iha ihb => simp [iha he.1, ihb he.2]
  | altL _ ih => exact ih he.1
  | altR _ ih => exact ih he.2
  | some _ ih => exact ih he
  | more _ _ iha ihb => simp [iha he, ihb he]
  | tag => exact he.elim

theorem reads_tgs_sublist {e : Core} {u : List Ev} (h : Reads e u) (he : e.StarsUntagged) :
    (Ev.tgs u).Sublist e.tagEvents := by
  induction h with
  | eps | none => exact List.nil_sublist _
  | sym => exact List.nil_sublist _
  | seq _ _ iha ihb => simpa [Core.tagEvents] using (iha he.1).append (ihb he.2)
  | altL _ ih => exact (ih he.1).trans (List.sublist_append_left _ _)
  | altR _ ih => exact (ih he.2).trans (List.sublist_append_right _ _)
  | some _ ih => exact ih he
  | stop => exact List.nil_sublist _
  | @more a u v ha hv _ _ =>
    have h1 := reads_untagged ha he
    have h2 := reads_untagged hv he
    simp [h1, h2]
  | tag _ ih =>
    simp only [Ev.tgs, Ev.tgs_append, Core.tagEvents, List.cons_append]
    exact ((ih he).append (List.Sublist.refl _)).cons_cons _

theorem mem_tagEvents : ∀ {e : Core} {x : Nat}, x ∈ e.tagEvents → x / 2 ∈ e.tagList
  | .eps, _, h | .sym _ _, _, h => by simp [Core.tagEvents] at h
  | .seq a b, _, h | .alt a b, _, h => by
    simp only [Core.tagEvents, Core.tagList, List.mem_append] at h ⊢
    rcases h with h | h
    · exact .inl (mem_tagEvents h)
    · exact .inr (mem_tagEvents h)
  | .opt a, _, h | .star a, _, h => mem_tagEvents (e := a) h
  | .tag k a, x, h => by
    simp only [Core.tagEvents, Core.tagList, List.mem_cons, List.mem_append] at h ⊢
    rcases h with (rfl | h) | (rfl | h)
    · exact .inl (by omega)
    · exact .inr (mem_tagEvents h)
    · exact .inl (by omega)
    · simp at h

theorem tagEvents_nodup : ∀ {e : Core}, e.tagList.Nodup → e.tagEvents.Nodup
  | .eps, _ | .sym _ _, _ => List.nodup_nil
  | .seq a b, h | .alt a b, h => by
    simp only [Core.tagList, Core.tagEvents, List.nodup_append] at h ⊢
    exact ⟨tagEvents_nodup h.1, tagEvents_nodup h.2.1,
      fun x hx y hy hxy => h.2.2 _ (mem_tagEvents hx) _ (mem_tagEvents hy) (by rw [hxy])⟩
  | .opt a, h | .star a, h => tagEvents_nodup (e := a) h
  | .tag k a, h => by
    simp only [Core.tagList, List.nodup_cons] at h
    have hk : ∀ x ∈ a.tagEvents, x / 2 ≠ k := fun x hx he => h.1 (he ▸ mem_tagEvents hx)
    simp only [Core.tagEvents, List.cons_append]
    rw [List.nodup_cons, List.nodup_append]
    refine ⟨fun h' => ?_, tagEvents_nodup h.2, by simp, fun x hx y hy hxy => ?_⟩
    · rcases List.mem_append.mp h' with h' | h'
      · exact hk _ h' (by omega)
      · simp at h'
    · rw [List.mem_singleton] at hy
      exact hk x hx (by omega)

theorem tagEvents_lt : ∀ {e : Core} {tags x : Nat}, (∀ k ∈ e.tagList, k < tags) → x ∈ e.tagEvents → x < 2 * tags := by
  intro e tags x h hx
  have := h _ (mem_tagEvents hx); omega

/-- The capture vector after `u`, for distinct tags in range: each tag's offset, or what it was. -/
theorem capsAfter_getElem? : ∀ (u : List Ev) (cs : Caps) (i j : Nat), (Ev.tgs u).Nodup →
    (∀ t ∈ Ev.tgs u, t < cs.size) → j < cs.size →
    (capsAfter cs i u)[j]? = if j ∈ Ev.tgs u then some (Ev.offsets.go j u i) else cs[j]?
  | [], _, _, _, _, _, _ => by simp [capsAfter, Ev.tgs]
  | .chr _ _ :: u, cs, i, j, hnd, hlt, hj => by
    simp only [capsAfter, Ev.tgs] at hnd hlt ⊢
    rw [capsAfter_getElem? u cs (i + 1) j hnd hlt hj]
    rfl
  | .tg t :: u, cs, i, j, hnd, hlt, hj => by
    simp only [capsAfter, Ev.tgs, List.nodup_cons, List.mem_cons] at hnd hlt ⊢
    have hs : (cs.set! t (some i)).size = cs.size := by simp
    rw [capsAfter_getElem? u _ i j hnd.2 (fun t' h => hs ▸ hlt t' (.inr h)) (hs ▸ hj)]
    simp only [Ev.offsets.go, Array.set!_eq_setIfInBounds, Array.getElem?_setIfInBounds]
    by_cases htj : t = j
    · subst htj
      simp [hnd.1, hlt t (.inl rfl)]
    · have : (t == j) = false := by simpa using htj
      simp [htj, this, Ne.symm htj]

theorem capsAfter_size : ∀ (u : List Ev) (cs : Caps) (i : Nat), (capsAfter cs i u).size = cs.size
  | [], _, _ => rfl
  | .chr _ _ :: u, cs, i => capsAfter_size u cs (i + 1)
  | .tg _ :: u, cs, i => by simp [capsAfter, capsAfter_size u]

theorem offsets_go_none : ∀ (u : List Ev) (i j : Nat), j ∉ Ev.tgs u → Ev.offsets.go j u i = none
  | [], _, _, _ => rfl
  | .chr _ _ :: u, i, j, h => offsets_go_none u (i + 1) j h
  | .tg t :: u, i, j, h => by
    simp only [Ev.tgs, List.mem_cons, not_or] at h
    simp only [Ev.offsets.go, beq_iff_eq, Ne.symm h.1, ite_false]
    exact offsets_go_none u i j h.2

/-- With distinct tags in range, the capture vector of a path is `capsOf`: each tag's offset. -/
theorem capsAfter_eq_capsOf (tags : Nat) (u : List Ev) (hnd : (Ev.tgs u).Nodup)
    (hlt : ∀ t ∈ Ev.tgs u, t < 2 * tags) :
    capsAfter (Array.replicate (2 * tags) none) 0 u = capsOf tags u := by
  apply Array.ext_getElem?
  intro j
  have hs := capsAfter_size u (Array.replicate (2 * tags) none) 0
  simp only [Array.size_replicate] at hs
  simp only [capsOf, List.getElem?_toArray, List.getElem?_map]
  by_cases hj : j < 2 * tags
  · rw [List.getElem?_range hj, Option.map_some,
      capsAfter_getElem? u _ 0 j hnd (by simpa using hlt) (by simpa using hj)]
    split
    · rfl
    · next h => simp [hj, Ev.offsets, offsets_go_none u 0 j h]
  · rw [List.getElem?_eq_none (by simp; omega), Array.getElem?_eq_none (by omega)]
    rfl

/--
**Captures are well-defined.** For an unambiguous pattern with no tag
inside a repetition, whose tags are distinct and below `tags` (as loading
numbers them): when `run` matches `w`, the capture vector it returns is the
tag offsets (`capsOf`) of the one reading of `w`.

For a rule author: each capture's text is fixed by the string alone, not by
the order in which an implementation tries alternatives.
-/
theorem run_captures (e : Core) (hst : e.StarsUntagged) (tags : Nat) (hnd : e.tagList.Nodup)
    (hlt : ∀ k ∈ e.tagList, k < tags) (hun : Unambiguous e.numbered) (w : List Char) (cs : Caps)
    (hrun : e.auto.run tags w = some cs) :
    ∀ u, Reads e.numbered u → Ev.text u = w → cs = capsOf tags u := by
  intro u hu ht
  obtain ⟨u₀, hp, ht₀, rfl⟩ := run_sound _ tags w cs hrun
  have hu₀ := (reads_iff_auto e hst u₀).mpr hp
  obtain rfl := hun u u₀ hu hu₀ (by rw [ht, ht₀])
  have hst' := (starsUntagged_numbered e).mpr hst
  have hsub := reads_tgs_sublist hu hst'
  have hnd' : e.numbered.tagEvents.Nodup := tagEvents_nodup (by rw [tagList_numbered]; exact hnd)
  refine capsAfter_eq_capsOf tags u (hnd'.sublist hsub) (fun t ht => ?_)
  exact tagEvents_lt (e := e.numbered) (by rw [tagList_numbered]; exact hlt) (hsub.subset ht)

end Haus.RuleLang
