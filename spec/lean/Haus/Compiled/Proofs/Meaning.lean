import Haus.Compiled.Decode
import Haus.Compiled.Proofs.Literals
import Haus.RuleLang.Proofs.Intervals

/-!
# What a condition means (rules.md §6)

The reference for the programs of `Program.lean`: an expression with its
calls written out (`Inl`), each parameter replaced by its argument (§6.4,
§9.4), and on it, by plain recursion:

* `Inl.eval`: its value (§6.2, §6.3, §6.6);
* `Inl.kind`, `Inl.WK`: its kind, and whether every part has the kind its
  place asks for (§6.1–§6.3);
* `Inl.iv`, `Inl.Fits`: its interval, and the 64-bit check (§6.5).

Nothing is shared here, nothing is worked out before, and there is no limit.
`eval_kind`, `eval_iv` and `eval_fits` say that the kinds and the intervals
are right about the values: every integer that a checked condition computes
fits 64 bits.
-/

namespace Haus.Compiled
open Haus Haus.RuleLang

/-- An expression of a condition, its calls written out. A name is an argument or a capture. -/
inductive Inl where
  | num (d : Dec)
  | str (s : String)
  | var (x : String)
  | has (a : Inl)
  | dflt (a : Inl) (d : ELit)
  | len (a : Inl)
  | neg (a : Inl)
  | not (a : Inl)
  | bin (op : BinOp) (a b : Inl)
  | cmp (op : CmpOp) (a b : Inl)
  | set (a : Inl) (ls : List ELit)
  | range (a lo hi : Inl)
  | and (a b : Inl)
  | or (a b : Inl)
  | ite (c a b : Inl)
  /-- `b`, the body of a call or what is left of it, beside the argument `a`: checked where it is written, used or not (§6.4). -/
  | beside (a b : Inl)
  deriving Inhabited

/-! ## Values -/

/-- The value of a literal: a number, as the integer it is, if it is one, and as a decimal; a text. -/
def ELit.val : ELit → V
  | .num d => .lit d.dnum.int? d.dnum
  | .str s => .text s s.length

/-- Whether a value is equal to a literal. The literals compared with a float are integers it holds exactly (§6.6). -/
def V.isLit (v : V) : ELit → Bool
  | .num d => match v with
    | .dec x => x == d.dnum
    | .flt (.rat n m) => n % m == 0 && some (n / (m : Int)) == d.dnum.int?
    | .flt _ => false
    | v => v.int?.isSome && v.int? == d.dnum.int?
  | .str s => match v with
    | .text t _ => t == s
    | _ => false

/-- `a op b`: two texts by their characters, anything else by order. -/
def V.cmp (op : CmpOp) : V → V → Bool
  | .text s _, .text t _ => match op with
    | .eq => s == t
    | .ne => !(s == t)
    | _ => false
  | a, b => op.ord (a.compare b)

/-- The value of an expression, `ρ` the values of its names. -/
def Inl.eval (ρ : String → V) : Inl → V
  | .num d => ELit.val (.num d)
  | .str s => ELit.val (.str s)
  | .var x => ρ x
  | .has a => .bool (match a.eval ρ with | .absent => false | _ => true)
  | .dflt a d => match a.eval ρ with | .absent => d.val | v => v
  | .len a => match a.eval ρ with
    | .text _ n | .size n => .int n
    | _ => .absent
  | .neg a => match (a.eval ρ).int? with | some x => .int (-x) | none => .absent
  | .not a => .bool !(a.eval ρ).isTrue
  | .bin op a b => match (a.eval ρ).int?, (b.eval ρ).int? with
    | some x, some y => .int (op.int x y)
    | _, _ => .absent
  | .cmp op a b => .bool ((a.eval ρ).cmp op (b.eval ρ))
  | .set a ls => .bool (ls.any (a.eval ρ).isLit)
  | .range a lo hi =>
    .bool (CmpOp.le.ord ((lo.eval ρ).compare (a.eval ρ)) && CmpOp.le.ord ((a.eval ρ).compare (hi.eval ρ)))
  | .and a b => .bool ((a.eval ρ).isTrue && (b.eval ρ).isTrue)
  | .or a b => .bool ((a.eval ρ).isTrue || (b.eval ρ).isTrue)
  | .ite c a b => if (c.eval ρ).isTrue then a.eval ρ else b.eval ρ
  | .beside _ b => b.eval ρ

/-! ## Kinds -/

/-- The kind of an expression, `κ` the kinds of its names. -/
def Inl.kind (κ : String → Kind) : Inl → Kind
  | .num d => if d.frac then .frac else .int
  | .str _ => .text
  | .var x => κ x
  | .dflt a _ => a.kind κ
  | .len _ | .neg _ | .bin _ _ _ => .int
  | .has _ | .not _ | .cmp _ _ _ | .set _ _ | .range _ _ _ | .and _ _ | .or _ _ => .bool
  | .ite _ a _ => a.kind κ
  | .beside _ b => b.kind κ

/-- The integer of a number literal, also one passed to a function. -/
def Inl.lit? : Inl → Option Int
  | .num d => d.dnum.int?
  | .beside _ b => b.lit?
  | _ => none

/-- A literal that can be compared with a number of the type `t`. -/
def Inl.LitFor (t : CmpTy) (x : Inl) : Prop := ∃ d, x = .num d ∧ litFits t d = true

/-- The kinds two sides of a comparison may have. -/
def CmpKinds (κ : String → Kind) (op : CmpOp) (a b : Inl) : Prop :=
  (a.kind κ = .int ∧ b.kind κ = .int) ∨ (a.kind κ = .text ∧ b.kind κ = .text ∧ (op = .eq ∨ op = .ne)) ∨
  ∃ t, (a.kind κ = .cmp t ∧ b.kind κ = .cmp t) ∨ (a.kind κ = .cmp t ∧ b.LitFor t) ∨ (b.kind κ = .cmp t ∧ a.LitFor t)

/-- `*`, `div` and `mod` have their literal. -/
def BinLit (op : BinOp) (a b : Inl) : Prop :=
  match op with
  | .mul => (∃ k, a.lit? = some k) ∨ ∃ k, b.lit? = some k
  | .div | .mod => ∃ k, b.lit? = some k ∧ 0 < k
  | _ => True

/-- Every part has the kind its place asks for; `may` are the captures that may be absent, named only in `has` and `??` (§6.3). -/
def Inl.WK (κ : String → Kind) (may : String → Bool) : Inl → Prop
  | .num _ | .str _ => True
  | .var x => may x = false
  | .has a => ∃ x, a = .var x
  | .dflt a d => (∃ x, a = .var x) ∧
      ((a.kind κ = .int ∧ ∃ n, d = .num n ∧ n.frac = false) ∨ (a.kind κ = .text ∧ ∃ s, d = .str s))
  | .len a => a.WK κ may ∧ (a.kind κ = .text ∨ a.kind κ = .bytes ∨ a.kind κ = .coll)
  | .neg a => a.WK κ may ∧ a.kind κ = .int
  | .not a => a.WK κ may ∧ a.kind κ = .bool
  | .bin op a b => a.WK κ may ∧ b.WK κ may ∧ a.kind κ = .int ∧ b.kind κ = .int ∧ BinLit op a b
  | .cmp op a b => a.WK κ may ∧ b.WK κ may ∧ CmpKinds κ op a b
  | .set a ls => a.WK κ may ∧ setKindOk ls.toArray (a.kind κ) = true
  | .range a lo hi => a.WK κ may ∧ lo.WK κ may ∧ hi.WK κ may ∧
      ((a.kind κ = .int ∧ lo.kind κ = .int ∧ hi.kind κ = .int) ∨ ∃ t, a.kind κ = .cmp t ∧ lo.LitFor t ∧ hi.LitFor t)
  | .and a b | .or a b => a.WK κ may ∧ b.WK κ may ∧ a.kind κ = .bool ∧ b.kind κ = .bool
  | .ite c a b => c.WK κ may ∧ a.WK κ may ∧ b.WK κ may ∧ c.kind κ = .bool ∧ a.kind κ = b.kind κ ∧
      (a.kind κ = .int ∨ a.kind κ = .bool)
  | .beside a b => a.WK κ may ∧ b.WK κ may

/-! ## Intervals and the 64-bit check -/

def ELit.iv : ELit → Option Iv
  | .num d => d.dnum.int?.map Iv.point
  | .str _ => none

def hull? : Option Iv → Option Iv → Option Iv
  | some x, some y => some (x.hull y)
  | _, _ => none

/-- The interval of an arithmetic operation; `a?`, `b?` the literals its sides are. -/
def binIv (op : BinOp) (a? b? : Option Int) (a b : Option Iv) : Option Iv :=
  match op with
  | .add => match a, b with | some x, some y => some (x.add y) | _, _ => none
  | .sub => match a, b with | some x, some y => some (x.sub y) | _, _ => none
  | .mul => match b?, a?, a, b with
    | some k, _, some x, _ => some (x.scale k)
    | none, some k, _, some y => some (y.scale k)
    | _, _, _, _ => none
  | .div => match b?, a with | some k, some x => some (x.fdiv k) | _, _ => none
  | .mod => b?.map Iv.fmod

/-- The interval of an expression (the table of §6.5), `ι` those of its names; none for one that is no integer. -/
def Inl.iv (ι : String → Option Iv) : Inl → Option Iv
  | .num d => ELit.iv (.num d)
  | .var x => ι x
  | .dflt a d => hull? (a.iv ι) d.iv
  | .len _ => some Iv.len
  | .neg a => (a.iv ι).map Iv.neg
  | .bin op a b => binIv op a.lit? b.lit? (a.iv ι) (b.iv ι)
  | .ite _ a b => hull? (a.iv ι) (b.iv ι)
  | .beside _ b => b.iv ι
  | .str _ | .has _ | .not _ | .cmp _ _ _ | .set _ _ | .range _ _ _ | .and _ _ | .or _ _ => none

/-- An interval within the signed 64-bit integers, or none. -/
def IvFits (i : Option Iv) : Prop := ∀ x, i = some x → x.fits = true

/-- A number literal fits itself, before a minus (§6.5); one with a fraction is only ever compared. -/
def Dec.Fits (d : Dec) : Prop := d.frac = true ∨ (Iv.point d.digits).fits = true

def ELit.Fits : ELit → Prop
  | .num d => d.Fits
  | .str _ => True

/--
The check of `x in { ls }` (§6.5), `i` the interval of `x`: when there is
one, `x` is an integer, and every whole number among the literals must fit
64 bits, as one beside it in a comparison must. (The literals an integer is
looked up among are whole numbers: `setKindOk`.)
-/
def SetFits (i : Option Iv) (ls : List ELit) : Prop :=
  i.isSome = true → ∀ d n, .num d ∈ ls → d.dnum.int? = some n → (Iv.point n).fits = true

/-- A number of kind compared-only: nothing is computed with it, so a literal it is compared with has any size (§6.6). -/
def Inl.Compared (κ : String → Kind) (x : Inl) : Prop := ∃ t, x.kind κ = .cmp t

def Inl.isNum : Inl → Prop
  | .num _ => True
  | _ => False

/-- **The 64-bit check** (§6.5): every integer expression, wherever it is written, lies within 64 bits. -/
def Inl.Fits (κ : String → Kind) (ι : String → Option Iv) : Inl → Prop
  | .num d => d.Fits
  | .str _ | .var _ | .has _ => True
  | .dflt a d => d.Fits ∧ IvFits (hull? (a.iv ι) d.iv)
  | .len a => a.Fits κ ι
  | .neg a => a.Fits κ ι ∧ IvFits ((a.iv ι).map Iv.neg)
  | .not a => a.Fits κ ι
  | .bin op a b => a.Fits κ ι ∧ b.Fits κ ι ∧ IvFits (binIv op a.lit? b.lit? (a.iv ι) (b.iv ι))
  | .cmp _ a b => (a.Fits κ ι ∨ a.isNum ∧ b.Compared κ) ∧ (b.Fits κ ι ∨ b.isNum ∧ a.Compared κ)
  | .set a ls => a.Fits κ ι ∧ SetFits (a.iv ι) ls
  | .range a lo hi => a.Fits κ ι ∧ (lo.Fits κ ι ∨ lo.isNum ∧ a.Compared κ) ∧ (hi.Fits κ ι ∨ hi.isNum ∧ a.Compared κ)
  | .and a b | .or a b => a.Fits κ ι ∧ b.Fits κ ι
  | .ite c a b => c.Fits κ ι ∧ a.Fits κ ι ∧ b.Fits κ ι ∧ IvFits (hull? (a.iv ι) (b.iv ι))
  | .beside a b => a.Fits κ ι ∧ b.Fits κ ι

/-! ## Kinds and intervals are right about the values -/

/-- A value of a kind. -/
def Kind.Has : Kind → V → Prop
  | .int, v => ∃ n, v.int? = some n
  | .cmp .decimal, v => ∃ d, v = .dec d
  | .cmp .int, v | .cmp .uint64, v => ∃ n, v = .int n
  | .cmp .f32, v | .cmp .f64, v => ∃ x, v = .flt x
  | .text, v => ∃ s n, v = .text s n
  | .bytes, v | .coll, v => ∃ n, v = .size n
  | .frac, v => ∃ n d, v = .lit n d
  | .bool, v => ∃ b, v = .bool b

/-- The values `ρ` of the names are of their kinds, within their intervals; only those of `may` can be absent. -/
structure EnvHas (κ : String → Kind) (may : String → Bool) (ι : String → Option Iv) (ρ : String → V) : Prop where
  has : ∀ x, ρ x ≠ .absent → (κ x).Has (ρ x)
  there : ∀ x, may x = false → ρ x ≠ .absent
  iv : ∀ x, κ x = .int → ∃ i, ι x = some i ∧ ∀ n, (ρ x).int? = some n → i.mem n

theorem Kind.Has.not_absent {k : Kind} {v : V} (h : k.Has v) : v ≠ .absent := by
  rintro rfl
  cases k with
  | cmp t => cases t <;> simp [Kind.Has] at h
  | _ => simp [Kind.Has, V.int?] at h

theorem ELit.int_val {d : Dec} (h : d.frac = false) : (ELit.val (.num d)).int? = some d.int := by
  simp only [ELit.val, V.int?, Dec.int?_int h]

variable {κ : String → Kind} {may : String → Bool} {ι : String → Option Iv} {ρ : String → V}

/-- A literal has its value. -/
theorem eval_lit : ∀ {x : Inl} {k : Int}, x.lit? = some k → (x.eval ρ).int? = some k
  | .num d, k, h => by simpa [Inl.eval, ELit.val, V.int?, Inl.lit?] using h
  | .beside _ b, k, h => eval_lit (x := b) (by simpa [Inl.lit?] using h)

/-- **An expression of a kind has a value of that kind** (rules.md §6.1). -/
theorem eval_kind (E : EnvHas κ may ι ρ) : ∀ {x : Inl}, x.WK κ may → (x.kind κ).Has (x.eval ρ)
  | .num d, _ => by
    simp only [Inl.kind]
    split
    · exact ⟨_, _, rfl⟩
    · next h => exact ⟨_, ELit.int_val (by simpa using h)⟩
  | .str s, _ => ⟨_, _, rfl⟩
  | .var x, h => E.has x (E.there x h)
  | .has _, _ | .not _, _ | .cmp _ _ _, _ | .set _ _, _ | .range _ _ _, _ | .and _ _, _ | .or _ _, _ => ⟨_, rfl⟩
  | .dflt a d, h => by
    obtain ⟨⟨x, rfl⟩, h⟩ := h
    simp only [Inl.kind, Inl.eval]
    by_cases ha : ρ x = .absent
    · rw [ha]
      rcases h with ⟨hk, n, rfl, hn⟩ | ⟨hk, s, rfl⟩ <;> simp only [Inl.kind] at hk <;> rw [hk]
      · exact ⟨_, ELit.int_val hn⟩
      · exact ⟨_, _, rfl⟩
    · have := E.has x ha
      cases hv : ρ x <;> first | exact absurd hv ha | (rw [hv] at this; exact this)
  | .len a, h => by
    have ha := eval_kind E h.1
    simp only [Inl.kind, Inl.eval]
    rcases h.2 with h2 | h2 | h2 <;> rw [h2] at ha
    · obtain ⟨_, _, ha⟩ := ha; rw [ha]; exact ⟨_, rfl⟩
    all_goals obtain ⟨_, ha⟩ := ha; rw [ha]; exact ⟨_, rfl⟩
  | .neg a, h => by
    have ha := eval_kind E h.1
    rw [h.2] at ha
    obtain ⟨n, ha⟩ := ha
    simp only [Inl.kind, Inl.eval, ha]; exact ⟨_, rfl⟩
  | .bin op a b, h => by
    have ha := eval_kind E h.1
    have hb := eval_kind E h.2.1
    rw [h.2.2.1] at ha; rw [h.2.2.2.1] at hb
    obtain ⟨n, ha⟩ := ha; obtain ⟨m, hb⟩ := hb
    simp only [Inl.kind, Inl.eval, ha, hb]; exact ⟨_, rfl⟩
  | .ite c a b, h => by
    simp only [Inl.kind, Inl.eval]
    split
    · exact eval_kind E h.2.1
    · rw [h.2.2.2.2.1]; exact eval_kind E h.2.2.1
  | .beside a b, h => eval_kind E (x := b) h.2

theorem hull?_some {a b : Option Iv} {i j : Iv} (ha : a = some i) (hb : b = some j) : hull? a b = some (i.hull j) := by
  rw [ha, hb]; rfl

/-- The parts of an expression, itself included. -/
def Inl.parts : Inl → List Inl
  | .num d => [.num d]
  | .str s => [.str s]
  | .var x => [.var x]
  | .has a => .has a :: a.parts
  | .dflt a d => .dflt a d :: a.parts
  | .len a => .len a :: a.parts
  | .neg a => .neg a :: a.parts
  | .not a => .not a :: a.parts
  | .bin op a b => .bin op a b :: (a.parts ++ b.parts)
  | .cmp op a b => .cmp op a b :: (a.parts ++ b.parts)
  | .set a ls => .set a ls :: a.parts
  | .range a lo hi => .range a lo hi :: (a.parts ++ lo.parts ++ hi.parts)
  | .and a b => .and a b :: (a.parts ++ b.parts)
  | .or a b => .or a b :: (a.parts ++ b.parts)
  | .ite c a b => .ite c a b :: (c.parts ++ a.parts ++ b.parts)
  | .beside a b => .beside a b :: (a.parts ++ b.parts)

theorem Inl.self_part (x : Inl) : x ∈ x.parts := by cases x <;> simp [Inl.parts]

/--
Every length the expression takes is at most 16,777,216, the interval that
§6.5 fixes for `len`. The reader of the value guarantees it for what the
value holds, and the reader of the schema for its literals: neither text is
longer (core §7). Without it the computation stays exact (this model's
integers have no size), but may leave its interval.
-/
def Inl.Short (ρ : String → V) (x : Inl) : Prop :=
  ∀ a, .len a ∈ x.parts → ∀ n, ((Inl.len a).eval ρ).int? = some n → Iv.len.mem n

/-- **An integer lies in its interval** (rules.md §6.5): every expression of kind integer has one. -/
theorem eval_iv (E : EnvHas κ may ι ρ) : ∀ {x : Inl}, x.WK κ may → x.Short ρ → x.kind κ = .int →
    ∃ i, x.iv ι = some i ∧ ∀ n, (x.eval ρ).int? = some n → i.mem n
  | .num d, _, _, hk => by
    have hf : d.frac = false := by simp only [Inl.kind] at hk; split at hk <;> simp_all
    refine ⟨.point d.int, by simp [Inl.iv, ELit.iv, Dec.int?_int hf], fun n hn => ?_⟩
    rw [show Inl.eval ρ (.num d) = ELit.val (.num d) from rfl, ELit.int_val hf] at hn
    cases hn; simp [Iv.mem, Iv.point]
  | .var x, _, _, hk => E.iv x hk
  | .dflt a d, h, _, hk => by
    obtain ⟨⟨x, rfl⟩, h⟩ := h
    obtain ⟨n, rfl, hn⟩ : ∃ n, d = .num n ∧ n.frac = false := by
      rcases h with ⟨_, h⟩ | ⟨h, _⟩
      · exact h
      · simp only [Inl.kind] at h hk; rw [h] at hk; cases hk
    obtain ⟨i, hi, hm⟩ := E.iv x hk
    have hd : ELit.iv (.num n) = some (.point n.int) := by simp [ELit.iv, Dec.int?_int hn]
    refine ⟨_, hull?_some (by simpa [Inl.iv] using hi) hd, fun m he => ?_⟩
    simp only [Inl.eval] at he
    by_cases ha : ρ x = .absent
    · rw [ha] at he
      simp only [ELit.int_val hn] at he
      cases he; exact Iv.hull_mem_right (by simp [Iv.mem, Iv.point])
    · refine Iv.hull_mem_left (hm m ?_)
      cases hv : ρ x <;> first | exact absurd hv ha | (rw [hv] at he; exact he)
  | .len a, _, hs, _ => ⟨_, rfl, hs a (Inl.self_part _)⟩
  | .neg a, h, hs, _ => by
    obtain ⟨i, hi, hm⟩ := eval_iv E h.1 (fun x hx => hs x (by simp [Inl.parts, hx])) h.2
    refine ⟨i.neg, by simp [Inl.iv, hi], fun n hn => ?_⟩
    simp only [Inl.eval] at hn
    cases ha : (a.eval ρ).int? with
    | none => rw [ha] at hn; cases hn
    | some m => rw [ha] at hn; cases hn; exact Iv.neg_mem (hm m ha)
  | .bin op a b, h, hs, _ => by
    obtain ⟨h1, h2, h3, h4, h5⟩ := h
    obtain ⟨i, hi, hi'⟩ := eval_iv E h1 (fun x hx => hs x (by simp [Inl.parts, hx])) h3
    obtain ⟨j, hj, hj'⟩ := eval_iv E h2 (fun x hx => hs x (by simp [Inl.parts, hx])) h4
    have ha := eval_kind E h1
    have hb := eval_kind E h2
    rw [h3] at ha; rw [h4] at hb
    obtain ⟨n, ha⟩ := ha; obtain ⟨m, hb⟩ := hb
    have he : ((Inl.bin op a b).eval ρ).int? = some (op.int n m) := by simp only [Inl.eval, ha, hb]; rfl
    have hn := hi' n ha; have hm := hj' m hb
    simp only [he, Inl.iv, hi, hj, Option.some.injEq]
    cases op with
    | add => exact ⟨_, rfl, fun _ h => by cases h; exact Iv.add_mem hn hm⟩
    | sub => exact ⟨_, rfl, fun _ h => by cases h; exact Iv.sub_mem hn hm⟩
    | mul =>
      cases hbl : b.lit? with
      | some k =>
        have : m = k := by have := eval_lit (ρ := ρ) hbl; rw [hb] at this; cases this; rfl
        subst this
        exact ⟨_, rfl, fun _ h => by cases h; exact Iv.scale_mem _ hn⟩
      | none =>
        obtain ⟨k, hk⟩ : ∃ k, a.lit? = some k := by
          rcases h5 with h5 | ⟨k, h5⟩
          · exact h5
          · rw [hbl] at h5; cases h5
        have : n = k := by have := eval_lit (ρ := ρ) hk; rw [ha] at this; cases this; rfl
        subst this
        simp only [binIv, hk]
        exact ⟨_, rfl, fun _ h => by cases h; rw [show BinOp.mul.int n m = m * n from Int.mul_comm _ _]; exact Iv.scale_mem _ hm⟩
    | div =>
      obtain ⟨k, hk, h0⟩ := h5
      have : m = k := by have := eval_lit (ρ := ρ) hk; rw [hb] at this; cases this; rfl
      subst this
      simp only [binIv, hk]
      exact ⟨_, rfl, fun _ h => by cases h; exact Iv.fdiv_mem h0 hn⟩
    | mod =>
      obtain ⟨k, hk, h0⟩ := h5
      have : m = k := by have := eval_lit (ρ := ρ) hk; rw [hb] at this; cases this; rfl
      subst this
      simp only [binIv, hk]
      exact ⟨_, rfl, fun _ h => by cases h; exact Iv.fmod_mem h0⟩
  | .ite c a b, h, hs, hk => by
    obtain ⟨_, h1, h2, _, h4, _⟩ := h
    obtain ⟨i, hi, hi'⟩ := eval_iv E h1 (fun x hx => hs x (by simp [Inl.parts, hx])) hk
    obtain ⟨j, hj, hj'⟩ := eval_iv E h2 (fun x hx => hs x (by simp [Inl.parts, hx])) (h4 ▸ hk)
    refine ⟨_, hull?_some hi hj, fun n hn => ?_⟩
    simp only [Inl.eval] at hn
    split at hn
    · exact Iv.hull_mem_left (hi' n hn)
    · exact Iv.hull_mem_right (hj' n hn)
  | .beside a b, h, hs, hk => eval_iv E (x := b) h.2 (fun x hx => hs x (by simp [Inl.parts, hx])) hk

theorem point_fits (n : Int) : (Iv.point n).fits = true ↔ -9223372036854775808 ≤ n ∧ n ≤ 9223372036854775807 := by
  unfold Iv.fits
  rw [Bool.and_eq_true]
  exact and_congr decide_eq_true_iff decide_eq_true_iff

/-- An integer expression that passed the check has an interval within 64 bits. -/
theorem fits_iv (hv : ∀ x, κ x = .int → IvFits (ι x)) : ∀ {x : Inl}, x.WK κ may → x.kind κ = .int → x.Fits κ ι → IvFits (x.iv ι)
  | .num d, _, hk, h => by
    have hf : d.frac = false := by simp only [Inl.kind] at hk; split at hk <;> simp_all
    intro i hi
    simp only [Inl.iv, ELit.iv, Dec.int?_int hf, Option.map_some, Option.some.injEq] at hi
    subst hi
    rcases h with h | h
    · rw [hf] at h; cases h
    · rw [point_fits] at h ⊢
      simp only [Dec.int]
      split <;> omega
  | .var x, _, hk, _ => hv x hk
  | .dflt a d, _, _, h => h.2
  | .len a, _, _, _ => by intro i hi; cases hi; rfl
  | .neg a, _, _, h => h.2
  | .bin op a b, _, _, h => h.2.2
  | .ite c a b, _, _, h => h.2.2.2
  | .beside a b, w, hk, h => fits_iv hv (x := b) w.2 hk h.2

/-- What the parts of a checked expression are: names, literals compared with a number of any size, or checked themselves. -/
theorem parts_ok : ∀ {x : Inl}, x.WK κ may → x.Fits κ ι → ∀ y ∈ x.parts,
    (∃ z, y = .var z) ∨ y.isNum ∨ (y.WK κ may ∧ y.Fits κ ι) := by
  have num : ∀ {x : Inl}, x.isNum → ∀ y ∈ x.parts, (∃ z, y = .var z) ∨ y.isNum ∨ (y.WK κ may ∧ y.Fits κ ι) := by
    intro x hx y hy
    cases x <;> simp only [Inl.isNum] at hx
    simp only [Inl.parts, List.mem_singleton] at hy
    subst hy; exact .inr (.inl trivial)
  intro x
  induction x with
  | num d => intro w h y hy; simp only [Inl.parts, List.mem_singleton] at hy; subst hy; exact .inr (.inl trivial)
  | str s => intro w h y hy; simp only [Inl.parts, List.mem_singleton] at hy; subst hy; exact .inr (.inr ⟨trivial, trivial⟩)
  | var x => intro w h y hy; simp only [Inl.parts, List.mem_singleton] at hy; exact .inl ⟨x, hy⟩
  | has a ih =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons] at hy
    rcases hy with rfl | hy
    · exact .inr (.inr ⟨w, h⟩)
    · obtain ⟨z, rfl⟩ := w; exact .inl ⟨z, by simpa [Inl.parts] using hy⟩
  | dflt a d ih =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons] at hy
    rcases hy with rfl | hy
    · exact .inr (.inr ⟨w, h⟩)
    · obtain ⟨⟨z, rfl⟩, _⟩ := w; exact .inl ⟨z, by simpa [Inl.parts] using hy⟩
  | len a ih | neg a ih | not a ih | set a ls ih =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons] at hy
    rcases hy with rfl | hy
    · exact .inr (.inr ⟨w, h⟩)
    · refine ih w.1 ?_ y hy
      first | exact h.1 | exact h
  | bin op a b iha ihb | and a b iha ihb | or a b iha ihb | beside a b iha ihb =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons, List.mem_append] at hy
    rcases hy with rfl | hy | hy
    · exact .inr (.inr ⟨w, h⟩)
    · exact iha w.1 h.1 y hy
    · refine ihb ?_ ?_ y hy
      · first | exact w.2.1 | exact w.2
      · first | exact h.2.1 | exact h.2
  | cmp op a b iha ihb =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons, List.mem_append] at hy
    rcases hy with rfl | hy | hy
    · exact .inr (.inr ⟨w, h⟩)
    · rcases h.1 with h1 | h1
      · exact iha w.1 h1 y hy
      · exact num h1.1 y hy
    · rcases h.2 with h1 | h1
      · exact ihb w.2.1 h1 y hy
      · exact num h1.1 y hy
  | range a lo hi iha ihl ihh =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons, List.mem_append] at hy
    rcases hy with rfl | (hy | hy) | hy
    · exact .inr (.inr ⟨w, h⟩)
    · exact iha w.1 h.1 y hy
    · rcases h.2.1 with h1 | h1
      · exact ihl w.2.1 h1 y hy
      · exact num h1.1 y hy
    · rcases h.2.2 with h1 | h1
      · exact ihh w.2.2.1 h1 y hy
      · exact num h1.1 y hy
  | ite c a b ihc iha ihb =>
    intro w h y hy
    simp only [Inl.parts, List.mem_cons, List.mem_append] at hy
    rcases hy with rfl | (hy | hy) | hy
    · exact .inr (.inr ⟨w, h⟩)
    · exact ihc w.1 h.1 y hy
    · exact iha w.2.1 h.2.1 y hy
    · exact ihb w.2.2.1 h.2.2.1 y hy

theorem parts_trans {x y z : Inl} (h : y ∈ x.parts) (h' : z ∈ y.parts) : z ∈ x.parts := by
  induction x with
  | num _ | str _ | var _ =>
    simp only [Inl.parts, List.mem_singleton] at h; subst h; exact h'
  | has a ih | dflt a _ ih | len a ih | neg a ih | not a ih | set a _ ih =>
    simp only [Inl.parts, List.mem_cons] at h ⊢
    rcases h with rfl | h
    · simpa only [Inl.parts, List.mem_cons] using h'
    · exact .inr (ih h)
  | bin _ a b iha ihb | cmp _ a b iha ihb | and a b iha ihb | or a b iha ihb | beside a b iha ihb =>
    simp only [Inl.parts, List.mem_cons, List.mem_append] at h ⊢
    rcases h with rfl | h | h
    · simpa only [Inl.parts, List.mem_cons, List.mem_append] using h'
    · exact .inr (.inl (iha h))
    · exact .inr (.inr (ihb h))
  | range a b c iha ihb ihc | ite a b c iha ihb ihc =>
    simp only [Inl.parts, List.mem_cons, List.mem_append] at h ⊢
    rcases h with rfl | (h | h) | h
    · simpa only [Inl.parts, List.mem_cons, List.mem_append] using h'
    · exact .inr (.inl (.inl (iha h)))
    · exact .inr (.inl (.inr (ihb h)))
    · exact .inr (.inr (ihc h))

/--
**Every integer a checked condition computes fits 64 bits** (rules.md §6.5):
in an expression that passed the kinds and the 64-bit check, every part of
kind integer has a value within the signed 64-bit integers, but a literal
that is only compared with a compared-only number.
-/
theorem eval_fits (E : EnvHas κ may ι ρ) (hv : ∀ x, κ x = .int → IvFits (ι x)) {x : Inl} (w : x.WK κ may) (h : x.Fits κ ι)
    (hs : x.Short ρ) {y : Inl} (hy : y ∈ x.parts) (hk : y.kind κ = .int) (hn : ¬ y.isNum) {n : Int}
    (he : (y.eval ρ).int? = some n) : Iv.i64.mem n := by
  have fit : ∀ {i : Iv}, i.fits = true → i.mem n → Iv.i64.mem n := by
    intro i h1 h2
    simp only [Iv.fits, Bool.and_eq_true, decide_eq_true_eq, Iv.mem] at *
    omega
  rcases parts_ok w h y hy with ⟨z, rfl⟩ | h1 | ⟨h1, h2⟩
  · obtain ⟨i, hi, hm⟩ := E.iv z hk
    exact fit (hv z hk i hi) (hm n he)
  · exact absurd h1 hn
  · obtain ⟨i, hi, hm⟩ := eval_iv E h1 (fun a ha => hs a (parts_trans hy ha)) hk
    exact fit (fits_iv hv h1 hk h2 i hi) (hm n he)

end Haus.Compiled
