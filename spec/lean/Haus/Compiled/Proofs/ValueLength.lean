import Haus.Compiled.ParseCount
import Haus.Linear.Bound
import Haus.Correct

/-!
# The characters of an example's value are counted right (`Parse.valueLen`)

The parser of schema files leaves values to the data parser, and finds the
place after one by going over its characters again: brackets that close,
strings and comments. `valueLen_ok`: what it counts is what the data parser
read, for every value. So the places of errors after a value are right, and
going over it takes as many steps as it has characters.
-/

set_option autoImplicit false

namespace Haus.Compiled
open Haus Haus.Grammar Haus.Sound

namespace Parse

/-- Going over `t` inside brackets passes exactly `t`. -/
def Goes (t : Text) : Prop := ∀ (d : Nat) (r : Text) (n : Nat), 1 ≤ d → r.head? ≠ some '"' → balanced .plain d (t ++ r) n = balanced .plain d r (n + t.length)

/-- The same, whatever comes after `t`: it holds no string. -/
def Passes (t : Text) : Prop := ∀ (d : Nat) (r : Text) (n : Nat), balanced .plain d (t ++ r) n = balanced .plain d r (n + t.length)

/-- Tactics for the two cases that `rcases` leaves. -/
macro "both" "[" a:term "," b:term "]" : tactic => `(tactic| (exact $a; exact $b))

/-- What starts with `t` doesn't start with a quote, if what follows doesn't. -/
def NoQuote (t : Text) : Prop := ∀ r : Text, r.head? ≠ some '"' → (t ++ r).head? ≠ some '"'

theorem NoQuote.nil : NoQuote [] := fun _ h => h
theorem NoQuote.cons {c : Char} {t : Text} (h : c ≠ '"') : NoQuote (c :: t) := fun r _ => by simpa using h
theorem NoQuote.comma {a b c : Text} (ha : NoQuote a) : NoQuote (a ++ ',' :: b ++ c) := fun r h => by
  rw [List.append_assoc, List.append_assoc]; exact ha _ (by simp)
theorem NoQuote.append {a b : Text} (ha : NoQuote a) (hb : NoQuote b) : NoQuote (a ++ b) := fun r h => by rw [List.append_assoc]; exact ha _ (hb r h)

theorem Passes.nil : Passes [] := fun _ _ _ => rfl
theorem Passes.append {a b : Text} (ha : Passes a) (hb : Passes b) : Passes (a ++ b) := fun d r n => by
  rw [List.append_assoc, ha d _ n, hb d r _, List.length_append, Nat.add_assoc]
theorem Passes.goes {t : Text} (h : Passes t) : Goes t := fun d r n _ _ => h d r n
theorem Passes.then {a b : Text} (ha : Passes a) (hb : Goes b) : Goes (a ++ b) := fun d r n hd hr => by
  rw [List.append_assoc, ha d _ n, hb d r _ hd hr, List.length_append, Nat.add_assoc]
theorem Goes.append {a b : Text} (ha : Goes a) (hb : Goes b) (h : NoQuote b) : Goes (a ++ b) := fun d r n hd hr => by
  rw [List.append_assoc, ha d _ n hd (h r hr), hb d r _ hd hr, List.length_append, Nat.add_assoc]

/-- A character that opens, closes and quotes nothing. -/
def Plain (c : Char) : Prop := c ≠ '"' ∧ c ≠ '/' ∧ c ≠ '(' ∧ c ≠ '[' ∧ c ≠ '{' ∧ c ≠ ')' ∧ c ≠ ']' ∧ c ≠ '}'

theorem balanced_plain {c : Char} (h : Plain c) (d : Nat) (r : Text) (n : Nat) : balanced .plain d (c :: r) n = balanced .plain d r (n + 1) := by
  obtain ⟨h1, h2, h3, h4, h5, h6, h7, h8⟩ := h
  rw [balanced]
  · simp [h3, h4, h5, h6, h7, h8]
  all_goals intros; simp_all

theorem Passes.plain : ∀ {t : Text}, (∀ c ∈ t, Plain c) → Passes t
  | [], _ => .nil
  | c :: t, h => fun d r n => by
    rw [List.cons_append, balanced_plain (h c List.mem_cons_self), Passes.plain (fun c hc => h c (List.mem_cons_of_mem _ hc)) d r _, List.length_cons]
    congr 1; omega

/-! ## Comments -/

theorem line_goes : ∀ (body : Text), LineBody body → ∀ (d : Nat) (r : Text) (n : Nat), balanced .line d (body ++ r) n = balanced .line d r (n + body.length)
  | [], _, _, _, _ => rfl
  | c :: body, h, d, r, n => by
    have hc : c ≠ '\n' := by
      rintro rfl
      have := (h '\n' List.mem_cons_self).1
      simp [isRawControl] at this
    rw [List.cons_append, balanced]
    simp only [beq_iff_eq, hc, ↓reduceIte]
    rw [line_goes body (fun c hc => h c (List.mem_cons_of_mem _ hc)), List.length_cons]
    congr 1; omega

mutual
theorem comment_goes {c : Text} : BlockComment c → ∀ (d : Nat) (r : Text) (n : Nat),
    balanced .plain d (c ++ r) n = balanced .plain d r (n + c.length) ∧ ∀ k, 1 ≤ k → balanced (.comment k) d (c ++ r) n = balanced (.comment k) d r (n + c.length)
  | .mk body hb, d, r, n => by
    have e : ['/', '*'] ++ body ++ ['*', '/'] ++ r = '/' :: '*' :: (body ++ '*' :: '/' :: r) := by simp
    have el : n + (['/', '*'] ++ body ++ ['*', '/']).length = n + 2 + body.length + 2 := by simp; omega
    rw [e, el]
    refine ⟨?_, fun k hk => ?_⟩
    · rw [balanced, body_goes hb 1 d r _ (Nat.le_refl _)]; rfl
    · rw [balanced, body_goes hb (k + 1) d r _ (by omega)]
      rw [ite_eq_right (by omega)]; rfl

theorem body_goes {b : Text} : CommentBody b → ∀ (k d : Nat) (r : Text) (n : Nat), 1 ≤ k →
    balanced (.comment k) d (b ++ '*' :: '/' :: r) n = balanced (if k ≤ 1 then .plain else .comment (k - 1)) d r (n + b.length + 2)
  | .nil, k, d, r, n, _ => by rw [List.nil_append, balanced]; rfl
  | .char c rest h1 h2 h3 h4, k, d, r, n, hk => by
    rw [List.cons_append, balanced]
    · rw [body_goes h4 k d r _ hk, List.length_cons]; congr 1; omega
    · intro r' he hr
      cases rest with
      | nil => exact (h3 he).2 rfl
      | cons x rest => simp at hr; exact (h3 he).1 (by simp [hr.1])
    · intro r' he hr
      cases rest with
      | nil => simp at hr
      | cons x rest => simp at hr; exact h2 he (by simp [hr.1])
  | .nested inner rest h1 h2, k, d, r, n, hk => by
    rw [List.append_assoc, (comment_goes h1 d _ n).2 k hk, body_goes h2 k d r _ hk, List.length_append]; congr 1; omega
end

theorem newline_plain {nl : Text} (h : Newline nl) : ∀ c ∈ nl, Plain c := by cases h <;> simp [Plain]

theorem blank_plain {c : Char} (h : isBlank c = true) : Plain c := by
  simp only [isBlank, Bool.or_eq_true, beq_iff_eq] at h
  rcases h with rfl | rfl <;> simp [Plain]

theorem ws_goes {w : Text} (h : WS w) : Passes w ∧ NoQuote w := by
  induction h with
  | nil => exact ⟨.nil, .nil⟩
  | blank c rest hc _ ih =>
    exact ⟨(Passes.plain (t := [c]) (by simpa using blank_plain hc)).append ih.1, .cons (blank_plain hc).1⟩
  | newline nl rest hn _ ih =>
    exact ⟨(Passes.plain (newline_plain hn)).append ih.1, by cases hn <;> exact .cons (by decide)⟩
  | lineComment body nl rest hb hn _ ih =>
    refine ⟨fun d r n => ?_, .cons (by decide)⟩
    have e : ['/', '/'] ++ body ++ nl ++ rest ++ r = '/' :: '/' :: (body ++ (nl ++ (rest ++ r))) := by simp
    rw [e, balanced, line_goes body hb]
    cases hn with
    | lf =>
      show balanced .line d ('\n' :: (rest ++ r)) _ = _
      rw [balanced]; simp only [beq_self_eq_true, ↓reduceIte]
      rw [ih.1 d r _]; congr 1; simp; omega
    | crlf =>
      show balanced .line d ('\r' :: '\n' :: (rest ++ r)) _ = _
      rw [balanced]; simp only [show (('\r' : Char) == '\n') = false from rfl, Bool.false_eq_true, ↓reduceIte]
      rw [balanced]; simp only [beq_self_eq_true, ↓reduceIte]
      rw [ih.1 d r _]; congr 1; simp; omega
  | blockComment c rest hc _ ih =>
    refine ⟨fun d r n => ?_, ?_⟩
    · rw [List.append_assoc, (comment_goes hc d _ n).1, ih.1 d r _, List.length_append, Nat.add_assoc]
    · cases hc; exact .cons (by decide)

/-! ## Strings -/

theorem string_step {c : Char} (h1 : c ≠ '"') (h2 : c ≠ '\\') (d : Nat) (r : Text) (n : Nat) :
    balanced .string d (c :: r) n = balanced .string d r (n + 1) ∧ stringLen (c :: r) n = stringLen r (n + 1) := by
  constructor
  · rw [balanced]
    · simp [h1]
    · intros; simp_all
  · rw [stringLen]
    all_goals intros; simp_all

theorem string_run : ∀ (t : Text), (∀ c ∈ t, c ≠ '"' ∧ c ≠ '\\') → ∀ (d : Nat) (r : Text) (n : Nat),
    balanced .string d (t ++ r) n = balanced .string d r (n + t.length) ∧ stringLen (t ++ r) n = stringLen r (n + t.length)
  | [], _, _, _, _ => ⟨rfl, rfl⟩
  | c :: t, h, d, r, n => by
    have hc := h c List.mem_cons_self
    have h1 := string_step hc.1 hc.2 d (t ++ r) n
    have h2 := string_run t (fun c hc => h c (List.mem_cons_of_mem _ hc)) d r (n + 1)
    rw [List.cons_append, h1.1, h1.2, h2.1, h2.2, List.length_cons]
    constructor <;> congr 1 <;> omega

theorem hex_char {c : Char} (h : isHexDigit c = true) : c ≠ '"' ∧ c ≠ '\\' ∧ Plain c := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> (rintro rfl; revert h; decide)

theorem escape_goes {e : Text} {c : Char} (h : Escape e c) (d : Nat) (r : Text) (n : Nat) :
    balanced .string d (e ++ r) n = balanced .string d r (n + e.length) ∧ stringLen (e ++ r) n = stringLen r (n + e.length) := by
  cases h with
  | unicode ds _ _ h _ =>
    have e : ['\\', 'u', '{'] ++ ds ++ ['}'] ++ r = '\\' :: 'u' :: (('{' :: ds ++ ['}']) ++ r) := by simp
    have h' := string_run ('{' :: ds ++ ['}']) (by
      intro c hc
      simp only [List.cons_append, List.mem_cons, List.mem_append, List.not_mem_nil, or_false] at hc
      rcases hc with rfl | hc | rfl
      · decide
      · exact ⟨(hex_char (h c hc)).1, (hex_char (h c hc)).2.1⟩
      · decide) d r (n + 2)
    rw [e, balanced, stringLen, h'.1, h'.2]
    constructor <;> congr 1 <;> simp <;> omega
  | _ => exact ⟨by simp [balanced], by simp [stringLen]⟩

theorem chars_goes {raw s : Text} (h : Chars BasicChar raw s) : ∀ (d : Nat) (r : Text) (n : Nat),
    balanced .string d (raw ++ '"' :: r) n = balanced .plain d r (n + raw.length + 1) ∧ stringLen (raw ++ '"' :: r) n = n + raw.length + 1 := by
  induction h with
  | nil => intro d r n; exact ⟨by simp [balanced], by simp [stringLen]⟩
  | char c raw s hc _ ih =>
    intro d r n
    have h1 := string_step hc.1 hc.2.1 d (raw ++ '"' :: r) n
    rw [List.cons_append, h1.1, h1.2, (ih d r _).1, (ih d r _).2, List.length_cons]
    exact ⟨by congr 1; omega, by omega⟩
  | escape e c raw s he _ ih =>
    intro d r n
    have h1 := escape_goes he d (raw ++ '"' :: r) n
    rw [List.append_assoc, h1.1, h1.2, (ih d r _).1, (ih d r _).2, List.length_append]
    exact ⟨by congr 1; omega, by omega⟩

/-- A basic string starts no block string, if no quote follows it. -/
theorem basic_head {L : Limits} {t : Text} {s : String} (h : BasicString L t s) {r : Text} (hr : r.head? ≠ some '"') :
    ∃ u, t ++ r = '"' :: u ∧ ∀ v, u ≠ '"' :: '"' :: v := by
  obtain ⟨raw, s, h, _⟩ := h
  refine ⟨raw ++ '"' :: r, by simp, fun v e => ?_⟩
  cases h with
  | nil => simp at e; exact hr (by rw [e]; rfl)
  | char c raw s hc _ => simp at e; exact hc.1 e.1
  | escape e' c raw s he _ => cases he <;> simp at e

theorem basic_goes {L : Limits} {t : Text} {s : String} (h : BasicString L t s) : Goes t := by
  intro d r n _ hr
  obtain ⟨u, e, hu⟩ := basic_head h hr
  rw [e, balanced]
  · obtain ⟨raw, s, h, _⟩ := h
    have : u = raw ++ '"' :: r := by simp at e; exact e.symm
    rw [this, (chars_goes h d r _).1]; congr 1; simp; omega
  · intro v hv; exact hu v hv

theorem findClose_goes : ∀ (t a b : Text), Parser.findClose t = some (a, b) → ∀ (d n : Nat),
    balanced .block d t n = balanced .plain d b (n + a.length + 3) ∧ blockLen t n = n + a.length + 3 := by
  intro t
  fun_induction Parser.findClose t with
  | case1 c r ih =>
    intro a b h d n
    cases h' : Parser.findClose r with
    | none => simp [h'] at h
    | some p =>
      simp [h'] at h
      obtain ⟨rfl, rfl⟩ := h
      have := ih _ _ h' d (n + 2)
      rw [balanced, blockLen, this.1, this.2]
      exact ⟨by congr 1; simp; omega, by simp; omega⟩
  | case2 r =>
    intro a b h d n
    cases h
    exact ⟨by simp [balanced], by simp [blockLen]⟩
  | case3 c r h1 h2 ih =>
    intro a b h d n
    cases h' : Parser.findClose r with
    | none => simp [h'] at h
    | some p =>
      simp [h'] at h
      obtain ⟨rfl, rfl⟩ := h
      have := ih _ _ h' d (n + 1)
      rw [balanced, blockLen, this.1, this.2]
      · exact ⟨by congr 1; simp; omega, by simp; omega⟩
      all_goals first | exact h1 | exact h2 | (intros; simp_all)
  | case4 => intro a b h; cases h

theorem block_run : ∀ (t : Text), (∀ c ∈ t, c ≠ '"' ∧ c ≠ '\\') → ∀ (d : Nat) (r : Text) (n : Nat),
    balanced .block d (t ++ r) n = balanced .block d r (n + t.length) ∧ blockLen (t ++ r) n = blockLen r (n + t.length)
  | [], _, _, _, _ => ⟨rfl, rfl⟩
  | c :: t, h, d, r, n => by
    have hc := h c List.mem_cons_self
    have h2 := block_run t (fun c hc => h c (List.mem_cons_of_mem _ hc)) d r (n + 1)
    have h1 : balanced .block d (c :: (t ++ r)) n = balanced .block d (t ++ r) (n + 1) ∧ blockLen (c :: (t ++ r)) n = blockLen (t ++ r) (n + 1) := by
      constructor
      · rw [balanced] <;> (intros; simp_all)
      · rw [blockLen] <;> (intros; simp_all)
    rw [List.cons_append, h1.1, h1.2, h2.1, h2.2, List.length_cons]
    constructor <;> congr 1 <;> omega

/-- A block string, from its first quotes on. -/
theorem block_ends {L : Limits} {t : Text} {s : String} (h : BlockString L t s) (r : Text) : ∃ u, t ++ r = '"' :: '"' :: '"' :: u ∧
    (∀ d n, balanced .block d u n = balanced .plain d r (n + t.length - 3)) ∧ (∀ n, blockLen u n = n + t.length - 3) := by
  cases h with
  | mk sp nl content indent ss hsp hnl hi hl hq _ =>
    have hlast : ∀ c, (content ++ indent).getLast? = some c → c ≠ '\\' ∧ c ≠ '"' := by
      intro c hc
      rw [List.getLast?_append] at hc
      cases hil : indent.getLast? with
      | some d =>
        rw [hil] at hc; simp at hc; subst hc
        have := hi d (List.mem_of_getLast? hil)
        constructor <;> rintro rfl <;> simp [isBlank] at this
      | none =>
        rw [hil] at hc; simp at hc
        rcases Complete.blockLines_last hl with rfl | h
        · simp at hc
        · rw [h] at hc; simp at hc; subst hc; decide
    have hf := findClose_goes _ _ _ (Complete.findClose_complete _ hq hlast r)
    have hr := block_run (sp ++ nl) (by
      intro c hc
      rcases List.mem_append.mp hc with hc | hc
      · have := hsp c hc; constructor <;> rintro rfl <;> simp [isBlank] at this
      · cases hnl <;> simp at hc <;> (first | (subst hc; decide) | (rcases hc with rfl | rfl <;> decide)))
    refine ⟨(sp ++ nl) ++ (content ++ indent ++ ['"', '"', '"'] ++ r), by simp, fun d n => ?_, fun n => ?_⟩
    · rw [(hr d _ n).1, (hf d _).1]; congr 1; simp; omega
    · rw [(hr 0 _ n).2, (hf 0 _).2]; simp; omega

theorem block_goes {L : Limits} {t : Text} {s : String} (h : BlockString L t s) : Goes t := by
  intro d r n _ _
  obtain ⟨u, e, h1, _⟩ := block_ends h r
  have : 3 ≤ t.length := by cases h; simp
  rw [e, balanced, h1]; congr 1; omega

/-! ## Numbers, bytes, names -/

theorem sepTail_chars {p : Char → Bool} {t : Text} (h : SepTail p t) : ∀ c ∈ t, c = '_' ∨ p c = true := by
  induction h with
  | nil => simp
  | digit c rest hc _ ih => intro x hx; rcases List.mem_cons.mp hx with rfl | hx; both [.inr hc, ih x hx]
  | sep c rest hc _ ih =>
    intro x hx
    rcases List.mem_cons.mp hx with rfl | hx
    · exact .inl rfl
    · rcases List.mem_cons.mp hx with rfl | hx; both [.inr hc, ih x hx]

theorem digits_chars {p : Char → Bool} {t : Text} (h : Digits p t) : ∀ c ∈ t, c = '_' ∨ p c = true := by
  obtain ⟨c, rest, rfl, hc, hr⟩ := h
  intro x hx; rcases List.mem_cons.mp hx with rfl | hx; both [.inr hc, sepTail_chars hr x hx]

theorem ident_plain {c : Char} (h : isIdentChar c = true) : Plain c := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> (rintro rfl; revert h; decide)

theorem digit_plain {c : Char} (h : c = '_' ∨ isDigit c = true) : Plain c := by
  rcases h with rfl | h
  · simp [Plain]
  · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> (rintro rfl; revert h; decide)

theorem number_plain {L : Limits} {t : Text} (h : NumberLit L t) : ∀ c ∈ t, Plain c := by
  have sign : ∀ {s : Text}, Sign s → ∀ c ∈ s, Plain c := by rintro s (rfl | rfl) <;> simp [Plain]
  cases h with
  | decimal s i f e hs hi hf he _ _ =>
    intro c hc
    simp only [List.mem_append] at hc
    rcases hc with ((hc | hc) | hc) | hc
    · exact sign hs c hc
    · cases hi with
      | zero => simp at hc; subst hc; simp [Plain]
      | nonzero d rest hd _ hr => rcases List.mem_cons.mp hc with rfl | hc; both [digit_plain (.inr hd), digit_plain (sepTail_chars hr c hc)]
    · rcases hf with rfl | ⟨ds, rfl, hd⟩
      · cases hc
      · rcases List.mem_cons.mp hc with rfl | hc; both [by simp [Plain], digit_plain (digits_chars hd c hc)]
    · rcases he with rfl | ⟨e, s, ds, rfl, he, hs, hd⟩
      · cases hc
      · simp only [List.cons_append, List.mem_cons, List.mem_append] at hc
        rcases hc with rfl | hc | hc
        · rcases he with rfl | rfl <;> simp [Plain]
        · rcases hs with rfl | rfl | rfl <;> simp at hc <;> subst hc <;> simp [Plain]
        · exact digit_plain (digits_chars hd c hc)
  | hex s ds hs hd _ _ =>
    intro c hc
    simp only [List.mem_append, List.mem_cons] at hc
    rcases hc with hc | rfl | rfl | hc
    · exact sign hs c hc
    · simp [Plain]
    · simp [Plain]
    · rcases digits_chars hd c hc with rfl | h; both [by simp [Plain], (hex_char h).2.2]
  | binary s ds hs hd _ =>
    intro c hc
    simp only [List.mem_append, List.mem_cons] at hc
    rcases hc with hc | rfl | rfl | hc
    · exact sign hs c hc
    · simp [Plain]
    · simp [Plain]
    · rcases digits_chars hd c hc with rfl | h
      · simp [Plain]
      · refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> (rintro rfl; revert h; decide)

theorem bytes_chars {t : Text} {bs : List UInt8} (h : ByteChars t bs) : ∀ c ∈ t, c ≠ '"' ∧ c ≠ '\\' := by
  induction h with
  | nil => simp
  | blank c raw bs hc _ ih =>
    intro x hx
    rcases List.mem_cons.mp hx with rfl | hx
    · constructor <;> rintro rfl <;> simp [isBlank] at hc
    · exact ih x hx
  | byte h l raw bs hh hl _ ih =>
    intro x hx
    rcases List.mem_cons.mp hx with rfl | hx
    · exact ⟨(hex_char hh).1, (hex_char hh).2.1⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · exact ⟨(hex_char hl).1, (hex_char hl).2.1⟩
      · exact ih x hx

theorem bytes_string {raw : Text} {bs : List UInt8} (h : ByteChars raw bs) (d : Nat) (r : Text) (n : Nat) :
    balanced .string d (raw ++ '"' :: r) n = balanced .plain d r (n + raw.length + 1) ∧ stringLen (raw ++ '"' :: r) n = n + raw.length + 1 := by
  have h1 := string_run raw (bytes_chars h) d ('"' :: r) n
  rw [h1.1, h1.2]
  exact ⟨by simp [balanced], by simp [stringLen]⟩

theorem tag_plain {t : Text} (h : Tag t) : ∀ c ∈ t, Plain c := by
  obtain ⟨c, cs, rfl, hc, h⟩ := h
  intro x hx
  rcases List.mem_cons.mp hx with rfl | hx
  · exact ident_plain (by simp [isIdentChar, hc])
  · exact ident_plain (h x hx)

theorem ident_plains {t : Text} (h : Ident t) : ∀ c ∈ t, Plain c := by
  obtain ⟨c, cs, rfl, hc, h⟩ := h
  intro x hx
  rcases List.mem_cons.mp hx with rfl | hx
  · exact ident_plain (by simp only [isLowerStart, isIdentChar, Bool.or_eq_true] at *; grind)
  · exact ident_plain (h x hx)

theorem key_goes {L : Limits} {t : Text} {x : String} (h : Key L t x) : Goes t := by
  cases h with
  | ident h _ => exact (Passes.plain (ident_plains h)).goes
  | quoted _ h => exact basic_goes h

/-! ## Values -/

/-- Brackets around what passes pass. -/
theorem brackets_go {o e : Char} {inner : Text} (ho : o = '(' ∧ e = ')' ∨ o = '[' ∧ e = ']' ∨ o = '{' ∧ e = '}') (h : Goes inner) (d : Nat) (r : Text) (n : Nat) :
    balanced .plain d (o :: inner ++ [e] ++ r) n = if d = 0 then n + inner.length + 2 else balanced .plain d r (n + inner.length + 2) := by
  have e1 : o :: inner ++ [e] ++ r = o :: (inner ++ e :: r) := by simp
  have he : (e :: r).head? ≠ some '"' := by rcases ho with ⟨_, rfl⟩ | ⟨_, rfl⟩ | ⟨_, rfl⟩ <;> simp
  have e2 : balanced .plain d (o :: (inner ++ e :: r)) n = balanced .plain (d + 1) (inner ++ e :: r) (n + 1) := by
    rcases ho with ⟨rfl, _⟩ | ⟨rfl, _⟩ | ⟨rfl, _⟩ <;> simp [balanced]
  have e3 : ∀ m, balanced .plain (d + 1) (e :: r) m = if d = 0 then m + 1 else balanced .plain d r (m + 1) := by
    intro m
    rcases ho with ⟨_, rfl⟩ | ⟨_, rfl⟩ | ⟨_, rfl⟩ <;> simp [balanced]
  rw [e1, e2, h (d + 1) _ _ (by omega) he, e3]
  split
  · omega
  · congr 1; omega

theorem brackets_goes {o e : Char} {inner : Text} (ho : o = '(' ∧ e = ')' ∨ o = '[' ∧ e = ']' ∨ o = '{' ∧ e = '}') (h : Goes inner) : Goes (o :: inner ++ [e]) := by
  intro d r n hd _
  rw [brackets_go ho h, ite_eq_right (by omega)]; congr 1; simp; omega

theorem blanks_plain {sp : Text} (h : ∀ c ∈ sp, isBlank c = true) : ∀ c ∈ sp, Plain c := fun c hc => blank_plain (h c hc)

/-- A comma and the blanks around it. -/
theorem comma_passes {w w' : Text} (hw : WS w) (hw' : WS w') : Passes (w ++ ',' :: w') ∧ NoQuote (w ++ ',' :: w') :=
  ⟨(ws_goes hw).1.append ((Passes.plain (t := [',']) (by simp [Plain])).append (ws_goes hw').1), (ws_goes hw).2.append (.cons (by decide))⟩

mutual
theorem val_goes {L : Limits} {n : Nat} {t : Text} {v : Value} : Val L n t v → Goes t
  | .number _ _ h => (Passes.plain (number_plain h)).goes
  | .string _ _ _ h => basic_goes h
  | .blockString _ _ _ h => block_goes h
  | .bytes _ raw bs h _ => fun d r n _ _ => by
    have e : ['x', '"'] ++ raw ++ ['"'] ++ r = 'x' :: '"' :: (raw ++ '"' :: r) := by simp
    rw [e, balanced_plain (by simp [Plain]), balanced]
    · rw [(bytes_string h d r _).1]; congr 1; simp; omega
    · intro v e
      cases h with
      | nil => simp at e; exact ‹r.head? ≠ some '"'› (by rw [e]; rfl)
      | blank c _ _ hc _ => simp at e; rw [e.1] at hc; simp [isBlank] at hc
      | byte c _ _ _ hc _ _ => simp at e; rw [e.1] at hc; revert hc; decide
  | .array _ _ _ hi => brackets_goes (by simp) (items_goes hi)
  | .record _ _ _ hr => record_goes hr
  | .tag _ _ ht _ => (Passes.plain (tag_plain ht)).goes
  | .payload _ t sp inner _ ht _ hs hi _ => by
    have e : t ++ sp ++ '(' :: inner ++ [')'] = (t ++ sp) ++ ('(' :: inner ++ [')']) := by simp
    rw [e]
    refine Passes.then (.plain fun c hc => ?_) (brackets_goes (by simp) (items_goes hi))
    rcases List.mem_append.mp hc with hc | hc
    both [tag_plain ht c hc, blanks_plain hs c hc]
  | .recordPayload _ t sp r _ ht _ hs hr => by
    refine Passes.then (.plain fun c hc => ?_) (record_goes hr)
    rcases List.mem_append.mp hc with hc | hc
    both [tag_plain ht c hc, blanks_plain hs c hc]

theorem items_goes {L : Limits} {n : Nat} {t : Text} {xs : List Value} : Items L n t xs → Goes t
  | .empty _ _ hw => (ws_goes hw).1.goes
  | .some _ _ _ _ hw hi => (ws_goes hw).1.then (itemsFrom_goes hi)

theorem itemsFrom_goes {L : Limits} {n : Nat} {t : Text} {xs : List Value} : ItemsFrom L n t xs → Goes t
  | .last _ _ _ _ hv hw => (val_goes hv).append (ws_goes hw).1.goes (ws_goes hw).2
  | .lastComma _ _ _ _ _ hv hw hw' => by
    rw [List.append_assoc]
    exact (val_goes hv).append (comma_passes hw hw').1.goes (comma_passes hw hw').2
  | .cons _ v w w' t _ _ hv hw hw' hi => by
    rw [List.append_assoc v, List.append_assoc v]
    exact (val_goes hv).append ((comma_passes hw hw').1.then (itemsFrom_goes hi)) ((ws_goes hw).2.comma)

theorem record_goes {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Record L n t fs → Goes t
  | .mk _ _ _ hf _ => brackets_goes (by simp) (fields_goes hf)

theorem fields_goes {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : Grammar.Fields L n t fs → Goes t
  | .empty _ _ hw => (ws_goes hw).1.goes
  | .some _ _ _ _ hw hi => (ws_goes hw).1.then (fieldsFrom_goes hi)

theorem fieldsFrom_goes {L : Limits} {n : Nat} {t : Text} {fs : List (String × Value)} : FieldsFrom L n t fs → Goes t
  | .last _ _ _ _ hv hw => (field_goes hv).append (ws_goes hw).1.goes (ws_goes hw).2
  | .lastComma _ _ _ _ _ hv hw hw' => by
    rw [List.append_assoc]
    exact (field_goes hv).append (comma_passes hw hw').1.goes (comma_passes hw hw').2
  | .cons _ v w w' t _ _ hv hw hw' hi => by
    rw [List.append_assoc v, List.append_assoc v]
    exact (field_goes hv).append ((comma_passes hw hw').1.then (fieldsFrom_goes hi)) ((ws_goes hw).2.comma)

theorem field_goes {L : Limits} {n : Nat} {t : Text} {x : String × Value} : Field L n t x → Goes t
  | .mk _ k w w' v _ _ hk hw hw' hv => by
    have e : k ++ w ++ ':' :: w' ++ v = k ++ ((w ++ ([':'] ++ w')) ++ v) := by simp
    rw [e]
    exact (key_goes hk).append (((ws_goes hw).1.append ((Passes.plain (t := [':']) (by simp [Plain])).append (ws_goes hw').1)).then (val_goes hv))
      (by rw [List.append_assoc]; exact (ws_goes hw).2.append (.cons (by decide)))
end

/-! ## The whole value -/

theorem takeWhile_all {p : Char → Bool} {t r : Text} (h : ∀ c ∈ t, p c = true) (hr : ∀ c, r.head? = some c → p c = false) :
    (t ++ r).takeWhile p = t ∧ (t ++ r).dropWhile p = r := by
  induction t with
  | nil =>
    cases r with
    | nil => simp
    | cons c r => have := hr c rfl; simp [this]
  | cons c t ih =>
    have hc := h c List.mem_cons_self
    have := ih fun c hc => h c (List.mem_cons_of_mem _ hc)
    simp [hc, this.1, this.2]

theorem mem_takeWhile' {p : Char → Bool} : ∀ {t : Text} {c : Char}, c ∈ t.takeWhile p → p c = true
  | x :: t, c, h => by
    rw [List.takeWhile_cons] at h
    split at h
    · rcases List.mem_cons.mp h with rfl | h
      · assumption
      · exact mem_takeWhile' h
    · cases h

/-- A tag whose payload starts with `u`: what is counted. -/
theorem valueLen_tag {c : Char} {t0 u : Text} (hc : isUpper c = true) (hu : ((c :: t0).dropWhile isIdentChar).dropWhile isBlank = u) (hh : u.head? = some '(' ∨ u.head? = some '{') :
    valueLen (c :: t0) = ((c :: t0).takeWhile isIdentChar).length + (((c :: t0).dropWhile isIdentChar).takeWhile isBlank).length + balanced .plain 0 u 0 := by
  have h1 : c ≠ '"' := by rintro rfl; revert hc; decide
  have h2 : c ≠ 'x' := by rintro rfl; revert hc; decide
  have h3 : ((c == '{' || c == '[') = false) := by
    rw [Bool.or_eq_false_iff]; constructor <;> (rw [beq_eq_false_iff_ne]; rintro rfl; revert hc; decide)
  unfold valueLen
  split
  · simp_all
  · simp_all
  · simp_all
  · next c' t' _ _ _ e =>
    cases e
    simp only [h3, hc, Bool.false_eq_true, ↓reduceIte, hu]
    cases u with
    | nil => simp at hh
    | cons d u => rcases hh with h | h <;> (simp at h; subst h; rfl)
  · simp_all

theorem valueLen_plainTag {c : Char} {t0 u : Text} (hc : isUpper c = true) (hu : ((c :: t0).dropWhile isIdentChar).dropWhile isBlank = u) (h1' : u.head? ≠ some '(') (h2' : u.head? ≠ some '{') :
    valueLen (c :: t0) = ((c :: t0).takeWhile isIdentChar).length := by
  have h1 : c ≠ '"' := by rintro rfl; revert hc; decide
  have h2 : c ≠ 'x' := by rintro rfl; revert hc; decide
  have h3 : ((c == '{' || c == '[') = false) := by
    rw [Bool.or_eq_false_iff]; constructor <;> (rw [beq_eq_false_iff_ne]; rintro rfl; revert hc; decide)
  unfold valueLen
  split
  · simp_all
  · simp_all
  · simp_all
  · next c' t' _ _ _ e =>
    cases e
    simp only [h3, hc, Bool.false_eq_true, ↓reduceIte, hu]
    split
    · simp at h1'
    · simp at h2'
    · rfl
  · simp_all

/-- What the data parser reads, `valueLen` counts; and its steps are at most five for each character read and two for each blank after a tag. -/
def Counts (t r : Text) : Prop := valueLen t + r.length = t.length ∧ Count.valueLenCost t + 5 * r.length ≤ 5 * t.length + 2 * Linear.blanks r + 14

theorem variant_len {L : Limits} {fuel b : Nat} {c : Char} {t0 r : Text} {v : Value} (hc : isUpper c = true) (h : (Parser.variant L fuel b).run (c :: t0) = .ok (v, r)) : Counts (c :: t0) r := by
  cases fuel with
  | zero => simp [Parser.variant] at h
  | succ fuel =>
  have key := Sound.values_ok L fuel
  simp only [Parser.variant, run_bind, run_takeWhile, run_get] at h
  have hl : ((c :: t0).takeWhile isIdentChar).length ≤ L.maxTextLength :=
    Classical.byContradiction fun hl => by simp [Sound.checkName_long hl] at h
  simp only [Sound.checkName_ok hl] at h
  have hsplit := congrArg List.length (List.takeWhile_append_dropWhile (p := isIdentChar) (l := c :: t0))
  have hsp := congrArg List.length (List.takeWhile_append_dropWhile (p := isBlank) (l := (c :: t0).dropWhile isIdentChar))
  rw [List.length_append] at hsplit hsp
  have cost : ∀ k, valueLen (c :: t0) = k → Count.valueLenCost (c :: t0) = k + 1 + (2 * ((c :: t0).takeWhile isIdentChar).length + 2 * (((c :: t0).dropWhile isIdentChar).takeWhile isBlank).length + 2) := by
    intro k hk; unfold Count.valueLenCost; simp only [hk, hc, ↓reduceIte]
  split at h
  · rename_i r0 hr0
    cases hit : (Parser.items L fuel b ')').run ('(' :: r0) with
    | error e => simp [hr0, hit] at h
    | ok res =>
      obtain ⟨xs, r1⟩ := res
      obtain ⟨inner, b', rfl, hr0', hits⟩ := key.2.2.2.2.1 b ')' '(' r0 xs r1 hit
      simp only [hr0, hit, run_bind] at h
      split at h
      · simp at h
      · simp at h
        obtain ⟨_, rfl⟩ := h
        have h1 := valueLen_tag hc hr0 (.inl rfl)
        have e : '(' :: r0 = '(' :: inner ++ [')'] ++ r1 := by rw [hr0']; simp
        rw [e, brackets_go (by simp) (items_goes hits)] at h1
        rw [hr0, e] at hsp
        simp only [List.length_append, List.length_cons, List.length_nil, ↓reduceIte] at h1 hsp hsplit
        unfold Counts; rw [cost _ h1, h1]; simp only [List.length_cons]; omega
  · rename_i r0 hr0
    cases hrec : (Parser.record L fuel b).run ('{' :: r0) with
    | error e => simp [hr0, hrec] at h
    | ok res =>
      obtain ⟨fs, r1⟩ := res
      obtain ⟨x, b', rfl, hx, hrecord⟩ := key.2.2.1 b r0 fs r1 hrec
      rw [hr0] at h
      simp only [run_bind, hrec, run_pure, Except.ok.injEq, Prod.mk.injEq] at h
      obtain ⟨_, rfl⟩ := h
      cases hrecord with
      | mk _ inner _ hf _ =>
      have h1 := valueLen_tag hc hr0 (.inr rfl)
      rw [hx, brackets_go (by simp) (fields_goes hf)] at h1
      rw [hr0, hx] at hsp
      simp only [List.length_append, List.length_cons, List.length_nil, ↓reduceIte] at h1 hsp hsplit
      unfold Counts; rw [cost _ h1, h1]; simp only [List.length_cons]; omega
  · next hn1 hn2 =>
    simp only [run_bind, run_set, run_pure, Except.ok.injEq, Prod.mk.injEq] at h
    obtain ⟨_, rfl⟩ := h
    have h1 := valueLen_plainTag hc rfl
      (by intro e; cases hu : ((c :: t0).dropWhile isIdentChar).dropWhile isBlank with
        | nil => rw [hu] at e; simp at e
        | cons d u => rw [hu] at e; simp at e; exact hn1 u (by rw [hu, e]))
      (by intro e; cases hu : ((c :: t0).dropWhile isIdentChar).dropWhile isBlank with
        | nil => rw [hu] at e; simp at e
        | cons d u => rw [hu] at e; simp at e; exact hn2 u (by rw [hu, e]))
    unfold Counts Linear.blanks; rw [cost _ h1, h1]; omega

/-- **The place after a value is found right**, and in steps linear in the value. -/
theorem valueLen_ok {L : Limits} {fuel b : Nat} {t r : Text} {v : Value} (h : (Parser.value L fuel b).run t = .ok (v, r)) : Counts t r := by
  cases fuel with
  | zero => simp [Parser.value] at h
  | succ fuel =>
  have key := Sound.values_ok L fuel
  -- The cost where there is no tag and no number.
  have cost : ∀ c t0, isUpper c = false → (c == '-' || isDigit c) = false → valueLen (c :: t0) + r.length = (c :: t0).length → Counts (c :: t0) r := by
    intro c t0 h1 h2 h3
    refine ⟨h3, ?_⟩
    unfold Count.valueLenCost
    simp only [h1, h2, Bool.false_eq_true, ↓reduceIte]
    omega
  simp only [Parser.value, run_bind, run_get] at h
  split at h
  · rename_i t0
    cases hrec : (Parser.record L fuel b).run ('{' :: t0) with
    | error e => simp [hrec] at h
    | ok res =>
      obtain ⟨fs, r1⟩ := res
      obtain ⟨x, b', rfl, hx, hrecord⟩ := key.2.2.1 b t0 fs r1 hrec
      simp [hrec] at h
      obtain ⟨_, rfl⟩ := h
      refine cost _ _ (by decide) (by decide) ?_
      have h1 : valueLen ('{' :: t0) = balanced .plain 0 ('{' :: t0) 0 := by simp [valueLen]
      cases hrecord with
      | mk _ inner _ hf _ =>
      rw [h1, hx, brackets_go (by simp) (fields_goes hf)]; simp; omega
  · rename_i t0
    cases hit : (Parser.items L fuel b ']').run ('[' :: t0) with
    | error e => simp [hit] at h
    | ok res =>
      obtain ⟨xs, r1⟩ := res
      obtain ⟨inner, b', rfl, ht0, hits⟩ := key.2.2.2.2.1 b ']' '[' t0 xs r1 hit
      simp [hit] at h
      obtain ⟨_, rfl⟩ := h
      refine cost _ _ (by decide) (by decide) ?_
      have h1 : valueLen ('[' :: t0) = balanced .plain 0 ('[' :: t0) 0 := by simp [valueLen]
      have e : '[' :: t0 = '[' :: inner ++ [']'] ++ r1 := by rw [ht0]; simp
      rw [h1, e, brackets_go (by simp) (items_goes hits)]; simp; omega
  · rename_i t0
    cases hb : (Parser.blockString L).run ('"' :: '"' :: '"' :: t0) with
    | error e => simp [hb] at h
    | ok res =>
      obtain ⟨str, r1⟩ := res
      obtain ⟨raw, heq, hbs⟩ := Sound.blockString_sound L t0 r1 str hb
      simp [hb] at h
      obtain ⟨_, rfl⟩ := h
      refine cost _ _ (by decide) (by decide) ?_
      obtain ⟨u, e, _, h2⟩ := block_ends hbs r1
      have hu : u = t0 := by rw [← heq] at e; simpa using e.symm
      have h3 : 3 ≤ raw.length := by cases hbs; simp
      have h1 : valueLen ('"' :: '"' :: '"' :: t0) = blockLen t0 3 := by simp [valueLen]
      rw [h1, ← hu, h2, hu, heq, List.length_append]; omega
  · rename_i t0 hq
    cases hb : (Parser.basicString L).run ('"' :: t0) with
    | error e => simp [hb] at h
    | ok res =>
      obtain ⟨str, r1⟩ := res
      obtain ⟨raw, heq, hbs⟩ := Sound.basicString_sound L t0 r1 str hb
      simp [hb] at h
      obtain ⟨_, rfl⟩ := h
      refine cost _ _ (by decide) (by decide) ?_
      have h1 : valueLen ('"' :: t0) = stringLen t0 1 := by
        unfold valueLen
        split
        · next e => cases e; exact (hq _ rfl).elim
        · next e => cases e; rfl
        · next e => cases e
        · next h1 h2 h3 e => cases e; first | exact (h2 rfl).elim | exact h2.elim
        · next e => cases e
      obtain ⟨raw, s, hch, _⟩ := hbs
      have e : t0 = raw ++ '"' :: r1 := by simpa using heq
      rw [h1, e, (chars_goes hch 0 r1 1).2]; simp; omega
  · rename_i t0
    obtain ⟨raw, bs, heq, hbc, _, _⟩ := Sound.bytes_sound L t0 r v h
    refine cost _ _ (by decide) (by decide) ?_
    have h1 : valueLen ('x' :: '"' :: t0) = stringLen t0 2 := by simp [valueLen]
    have e : t0 = raw ++ '"' :: r := by simpa using heq
    rw [h1, e, (bytes_string hbc 0 r 2).2]; simp; omega
  · rename_i c t0 n1 n2 n3 n4 n5
    split at h
    · next hn =>
      have hu : isUpper c = false := by
        cases hu : isUpper c with
        | false => rfl
        | true =>
          exfalso
          simp only [Bool.or_eq_true, beq_iff_eq] at hn
          rcases hn with rfl | hn
          · revert hu; decide
          · simp [isUpper, isDigit] at hu hn; exact absurd (Char.le_trans hu.1 hn.2) (by decide)
      simp only [Parser.number, run_bind, run_get] at h
      rcases hl : Parser.lexNumber (c :: t0) with _ | n
      · simp [hl] at h
      · simp only [hl] at h
        have h2 := congrArg List.length (Sound.lexNumber_spec _ n hl).1
        have hr : r = n.rest := by
          split at h
          · simp at h
          · split at h
            · simp at h
            · split at h
              · simp at h
              · split at h
                · simp at h
                · simp at h; exact h.2.symm
        have h1 : valueLen (c :: t0) = n.literal.length := by
          unfold valueLen
          split
          · next e => cases e; exact (n4 rfl).elim
          · next e => cases e; exact (n4 rfl).elim
          · next e => cases e; exact (n5 _ rfl rfl).elim
          · next e =>
            cases e
            have hb : (c == '{' || c == '[') = false := by
              rw [Bool.or_eq_false_iff]
              exact ⟨by rw [beq_eq_false_iff_ne]; rintro rfl; exact n1 rfl, by rw [beq_eq_false_iff_ne]; rintro rfl; exact n2 rfl⟩
            simp only [hb, hu, hl, Bool.false_eq_true, ↓reduceIte]
          · next e => cases e
        rw [List.length_append] at h2
        have h3 := Linear.lexNumberCost_le (c :: t0)
        rw [hl] at h3
        simp only [Linear.litLen] at h3
        refine ⟨by rw [h1, hr]; exact h2, ?_⟩
        unfold Count.valueLenCost
        simp only [hu, hn, Bool.false_eq_true, ↓reduceIte, h1]
        rw [hr]; omega
    · split at h
      · next hu => exact variant_len hu h
      · split at h <;> simp at h
  · simp at h

end Parse
end Haus.Compiled
