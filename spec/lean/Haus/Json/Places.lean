import Haus.Json.Text

/-!
# Where an error in JSON text is (spec §8)

Every error of `JSON.parse` has a place in the text, or at its end
(`parse_error_within`): `remaining`, the characters left of the text there,
is at most what the text has. Which place it is, the reader says
(`Haus.Json.Text`), and its examples pin.
-/

namespace Haus.JSON
open Haus

/-- An error with a place in a text of `m` characters, or at its end. -/
def Error.Within (m : Nat) (e : Error) : Prop := ∃ n, e.remaining = some n ∧ n ≤ m

theorem Error.at_within {m : Nat} {c : Code} {s : String} {t : Text} (h : t.length ≤ m) : (Error.at c s t).Within m :=
  ⟨_, rfl, h⟩

/-- What a part of the reader gives, in a text of `m` characters: something and the rest of it, or an error in it. -/
def InText {α : Type} (m : Nat) : Except Error (α × Text) → Prop
  | .ok (_, r) => r.length ≤ m
  | .error e => e.Within m

theorem skipWs_length (t : Text) : (skipWs t).length ≤ t.length := (List.dropWhile_sublist _).length_le

theorem hex4_length {t r : Text} {n : Nat} (h : hex4 t = some (n, r)) : r.length ≤ t.length := by
  unfold hex4 at h
  split at h
  · split at h
    · cases h; simp; omega
    · cases h
  · cases h

section
variable {L : Limits} {strict : Bool} {m : Nat}

theorem strChars_inText {q : Text} (hq : q.length ≤ m) : ∀ (fuel : Nat) (t : Text) (acc : List Char) (n : Nat),
    t.length ≤ m → InText m (strChars L strict q fuel t acc n)
  | 0, _, _, _, h => Error.at_within h
  | f + 1, t, acc, n, h => by
    have ih := strChars_inText hq f
    unfold strChars
    split
    · exact Error.at_within h
    split
    · exact Error.at_within hq
    · simp only [List.length_cons] at h; exact Nat.le_trans (Nat.le_succ _) h
    · rename_i c r
      have hr : r.length ≤ m := by simp only [List.length_cons] at h; omega
      dsimp only
      split
      case h_9 =>
        split
        · exact Error.at_within h
        · rename_i u r1 h1
          have hr1 := Nat.le_trans (hex4_length h1) hr
          split
          · split
            · rename_i r2
              have hr2 : r2.length ≤ m := by simp only [List.length_cons] at hr1; omega
              split
              · rename_i h2
                split
                · exact ih _ _ _ (Nat.le_trans (hex4_length h2) hr2)
                · exact Error.at_within h
              · exact Error.at_within hr1
            · exact Error.at_within h
          · split
            · exact Error.at_within h
            · exact ih _ _ _ hr1
      all_goals first
        | exact ih _ _ _ hr
        | exact Error.at_within h
    · exact Error.at_within h
    · rename_i r _ _ _
      split
      · exact Error.at_within h
      · split
        · split <;> exact Error.at_within h
        · exact ih _ _ _ (by simp only [List.length_cons] at h; omega)

theorem numberStop_length {t : Text} (ht : t.length ≤ m) : ∀ (r : Text) (s : NumberAt),
    r.length ≤ m → (numberStop t s r).length ≤ m
  | [], s, _ => by unfold numberStop; split <;> simp [ht]
  | c :: r, s, h => by
    unfold numberStop
    split
    · split
      · exact h
      · exact ht
    · exact numberStop_length ht r _ (by simp only [List.length_cons] at h; omega)

theorem number_inText {t : Text} (h : t.length ≤ m) : InText m (number L t) := by
  unfold number
  dsimp only
  split
  · refine Error.at_within ?_
    unfold numberErrorAt
    split
    · exact numberStop_length h t _ h
    · exact h
  · split
    · exact Error.at_within h
    · exact Nat.le_trans (List.dropWhile_sublist _).length_le h

theorem word_inText {w : String} {j : JSON} {t : Text} (h : t.length ≤ m) : InText m (word w j t) := by
  unfold word
  split
  · simp only [InText, List.length_drop]; omega
  · exact Error.at_within h

/-- The reader's three functions, by induction on the fuel. -/
theorem read_inText : ∀ fuel : Nat,
    (∀ d t, t.length ≤ m → InText m (value L strict fuel d t)) ∧
    (∀ d t acc, t.length ≤ m → InText m (items L strict fuel d t acc)) ∧
    (∀ d t acc keys, t.length ≤ m → InText m (members L strict fuel d t acc keys))
  | 0 => by
    refine ⟨?_, ?_, ?_⟩ <;> intros <;> simp only [value, items, members] <;> exact Error.at_within ‹_›
  | f + 1 => by
    obtain ⟨hv, hi, hm⟩ := read_inText f
    have ws {t : Text} (h : t.length ≤ m) : (skipWs t).length ≤ m := Nat.le_trans (skipWs_length t) h
    have tail {c : Char} {t : Text} (h : (c :: t).length ≤ m) : t.length ≤ m := Nat.le_trans (Nat.le_succ _) h
    refine ⟨?_, ?_, ?_⟩
    · intro d t h
      simp only [value]
      split
      · split
        · exact Error.at_within h
        · have h' := ws (tail h)
          split
          · rename_i he; rw [he] at h'; exact tail h'
          · exact hm _ _ _ _ h'
      · split
        · exact Error.at_within h
        · have h' := ws (tail h)
          split
          · rename_i he; rw [he] at h'; exact tail h'
          · exact hi _ _ _ h'
      · rename_i r
        have hs := strChars_inText (L := L) (strict := strict) h (L.maxTextLength + 2) r [] 0 (tail h)
        cases he : strChars L strict ('"' :: r) (L.maxTextLength + 2) r [] 0 <;> rw [he] at hs <;> exact hs
      · exact word_inText h
      · exact word_inText h
      · exact word_inText h
      · split
        · exact number_inText h
        · exact Error.at_within h
      · exact Error.at_within h
    · intro d t acc h
      have hx := hv d t h
      simp only [items, bind, Except.bind]
      split
      · rename_i he; rw [he] at hx; exact hx
      · rename_i p he
        rw [he] at hx
        have h' := ws (show p.2.length ≤ m from hx)
        split
        · rename_i hc; rw [hc] at h'; exact hi _ _ _ (ws (tail h'))
        · rename_i hc; rw [hc] at h'; exact tail h'
        · exact Error.at_within h'
    · intro d t acc keys h
      simp only [members, bind, Except.bind]
      split
      · rename_i r
        have hs := strChars_inText (L := L) (strict := strict) h (L.maxTextLength + 2) r [] 0 (tail h)
        split
        · rename_i he; rw [he] at hs; exact hs
        · rename_i p he
          rw [he] at hs
          have h1 := ws (show p.2.length ≤ m from hs)
          split
          · exact Error.at_within h
          split
          · rename_i r1 hc
            rw [hc] at h1
            have hx := hv d (skipWs r1) (ws (tail h1))
            split
            · rename_i he; rw [he] at hx; exact hx
            · rename_i p' he
              rw [he] at hx
              have h2 := ws (show p'.2.length ≤ m from hx)
              split
              · rename_i hc; rw [hc] at h2; exact hm _ _ _ _ (ws (tail h2))
              · rename_i hc; rw [hc] at h2; exact tail h2
              · exact Error.at_within h2
          · exact Error.at_within h1
      · exact Error.at_within h

/-- **An error in a JSON text has a place in it**, or at its end. -/
theorem parseText_error_within {d : Nat} {t : Text} {e : Error} (h : parseText L strict d t = .error e) :
    e.Within t.length := by
  simp only [parseText, bind, Except.bind] at h
  split at h
  · cases h; exact Error.at_within (Nat.le_refl _)
  have hv := (read_inText (L := L) (strict := strict) (m := t.length) (2 * t.length + 4)).1 d (skipWs t) (skipWs_length t)
  split at h
  · rename_i he; rw [he] at hv; cases h; exact hv
  · rename_i he
    rw [he] at hv
    split at h
    · cases h
    · cases h; exact Error.at_within (Nat.le_trans (skipWs_length _) hv)

theorem dropBom_length (t : Text) : (dropBom t).length ≤ t.length := by
  unfold dropBom; split <;> simp

theorem parseDepth_error_within {d : Nat} {t : Text} {e : Error} (h : parseDepth L d t = .error e) : e.Within t.length :=
  have ⟨n, hn, hl⟩ := parseText_error_within h
  ⟨n, hn, Nat.le_trans hl (dropBom_length t)⟩

/-- **Every error of `parse` has a place** (§8), in the text or at its end, so `Error.place` gives a line and a column. -/
theorem parse_error_within {t : Text} {e : Error} (h : parse L t = .error e) : e.Within t.length :=
  parseDepth_error_within h

end

end Haus.JSON
