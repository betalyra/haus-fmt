(* Floats (spec §15): a number's exact decimal rounded to binary64 or
   binary32 (ties to even), and a float written in its one spelling. *)

(* A decimal as its digits without leading or trailing zeros and the
   exponent n with value = 0.d1d2… × 10^n; zero has no digits. *)
let decimal_parts (lit : string) : bool * string * int =
  let neg = String.length lit > 0 && lit.[0] = '-' in
  let s = if neg then String.sub lit 1 (String.length lit - 1) else lit in
  let mant, exp =
    match String.index_from_opt s 0 'e' with
    | Some i -> (String.sub s 0 i, int_of_string (String.sub s (i + 1) (String.length s - i - 1)))
    | None -> (s, 0)
  in
  let ip, fp =
    match String.index_opt mant '.' with
    | Some i -> (String.sub mant 0 i, String.sub mant (i + 1) (String.length mant - i - 1))
    | None -> (mant, "")
  in
  let all = ip ^ fp in
  let n = String.length all in
  let a = ref 0 in
  while !a < n && all.[!a] = '0' do incr a done;
  let b = ref n in
  while !b > !a && all.[!b - 1] = '0' do decr b done;
  if !a >= !b then (neg, "", 0)
  else (neg, String.sub all !a (!b - !a), String.length ip - !a + exp)

(* Compare the magnitudes of two decimals given as [decimal_parts]. *)
let compare_mag (d1, n1) (d2, n2) =
  match (d1, d2) with
  | "", "" -> 0
  | "", _ -> -1
  | _, "" -> 1
  | _ ->
      if n1 <> n2 then compare n1 n2
      else
        let l = max (String.length d1) (String.length d2) in
        let pad d = d ^ String.make (l - String.length d) '0' in
        compare (pad d1) (pad d2)

(* The exact decimal value of a finite double, as a literal. *)
let exact (x : float) = Printf.sprintf "%.1100f" x

let to_f32 (x : float) = Int32.float_of_bits (Int32.bits_of_float x)
let f32_max = Int32.float_of_bits 0x7F7FFFFFl

(* The next binary32 value after [f] away from zero ([up]) or towards it. *)
let f32_step (f : float) ~away =
  let b = Int32.bits_of_float f in
  Int32.float_of_bits (if away then Int32.add b 1l else Int32.sub b 1l)

type rounded = Finite of float | Overflow

(* The powers of ten that a double holds exactly. *)
let powers =
  [| 1e0; 1e1; 1e2; 1e3; 1e4; 1e5; 1e6; 1e7; 1e8; 1e9; 1e10; 1e11; 1e12; 1e13; 1e14; 1e15; 1e16; 1e17; 1e18; 1e19; 1e20; 1e21; 1e22 |]

(* The double nearest to a normalized literal without an exponent, of at most
   15 digits, 22 of them after the point: one division of two numbers that
   doubles hold exactly, so it is rounded once. NaN for any other literal. *)
let quick (lit : string) : float =
  let len = String.length lit in
  let rec go i n point =
    if n >= 1_000_000_000_000_000 then Float.nan
    else if i = len then
      let scale = if point < 0 then 0 else len - point in
      if scale > 22 then Float.nan
      else
        let x = Float.of_int n /. powers.(scale) in
        if lit.[0] = '-' then -.x else x
    else
      match lit.[i] with
      | '0' .. '9' as c -> go (i + 1) ((10 * n) + Char.code c - 48) point
      | '.' -> go (i + 1) n (i + 1)
      | _ -> Float.nan
  in
  if len = 0 then Float.nan else go (if lit.[0] = '-' then 1 else 0) 0 (-1)

let nearest lit =
  let x = quick lit in
  if Float.is_nan x then float_of_string lit else x

(* A normalized literal rounded to binary64. *)
let to_float64 (lit : string) : rounded =
  let x = nearest lit in
  if Float.is_finite x then Finite x else Overflow

(* A normalized literal rounded to binary32, directly from its decimal: the
   double nearest to it rounds to the right binary32 value unless it lies
   exactly halfway between two of them, where the decimal decides. *)
let to_float32 (lit : string) : rounded =
  let d = nearest lit in
  let sign v = Float.copy_sign v d in
  let mag = Float.abs d in
  let decide lo hi mid =
    (* the decimal's magnitude against the halfway point [mid] *)
    let magnitude lit = let _, digits, n = decimal_parts lit in (digits, n) in
    let c = compare_mag (magnitude lit) (magnitude (exact mid)) in
    if c < 0 then lo else if c > 0 then hi
    else if Int32.logand (Int32.bits_of_float lo) 1l = 0l then lo
    else hi
  in
  if mag = Float.infinity then Overflow
  else begin
    (* the halfway point between the largest binary32 and 2^128 *)
    let top = f32_max +. Float.pow 2. 103. in
    if mag > top then Overflow
    else if mag = top then (match decide f32_max Float.infinity top with v when v = Float.infinity -> Overflow | v -> Finite (sign v))
    else begin
      let f = to_f32 mag in
      if f = mag then Finite (sign f)
      else begin
        let other = if f < mag then f32_step f ~away:true else f32_step f ~away:false in
        let lo = Float.min f other and hi = Float.max f other in
        let mid = (lo +. hi) /. 2. in
        if mag = mid then Finite (sign (decide lo hi mid)) else Finite (sign f)
      end
    end
  end

(* ── writing (spec §15, "Floats") ── *)

let layout neg (digits : string) (n : int) =
  let k = String.length digits in
  let body =
    if k <= n && n <= 21 then digits ^ String.make (n - k) '0'
    else if 0 < n && n <= 21 then String.sub digits 0 n ^ "." ^ String.sub digits n (k - n)
    else if -6 < n && n <= 0 then "0." ^ String.make (-n) '0' ^ digits
    else
      let e = n - 1 in
      String.make 1 digits.[0] ^ (if k > 1 then "." ^ String.sub digits 1 (k - 1) else "") ^ "e" ^ string_of_int e
  in
  if neg then "-" ^ body else body

(* The spelling of [x], if it has one of at most [digits] digits, for 1e-5 <=
   |x| < 10^digits. [digits] are so few (15 for a binary64, 6 for a binary32)
   that no two decimals of that many round to one float ([round] rounds a
   double to the type). So it is [x] rounded to them, if that reads back as
   [x], without the zeros at its end. Scaled to a whole number, that is off by
   less than a half, and dividing it again rounds as reading it does. *)
let few_digits ~digits ~(round : float -> float) (x : float) : string option =
  let a = Float.abs x in
  if not (a >= 1e-5 && a < powers.(digits)) then None
  else begin
    let rec whole_digits i = if a < powers.(i) then i else whole_digits (i + 1) in
    let whole = whole_digits 0 in
    let scale = digits - whole in
    let n = int_of_float ((a *. powers.(scale)) +. 0.5) in
    if round (Float.of_int n /. powers.(scale)) <> a then None
    else begin
      let rec trim n scale = if scale > 0 && n mod 10 = 0 then trim (n / 10) (scale - 1) else (n, scale) in
      let n, scale = trim n scale in
      let sign = if x < 0. then 1 else 0 in
      let out = Bytes.make (sign + max 1 whole + if scale > 0 then scale + 1 else 0) '-' in
      (* from the last digit to the first *)
      let rec put i n =
        if i >= sign then
          if scale > 0 && i = Bytes.length out - 1 - scale then begin
            Bytes.set out i '.';
            put (i - 1) n
          end
          else begin
            Bytes.set out i (Char.chr (48 + (n mod 10)));
            put (i - 1) (n / 10)
          end
      in
      put (Bytes.length out - 1) n;
      Some (Bytes.unsafe_to_string out)
    end
  end

(* The fewest digits that read back as [x] ([back] rounds a literal as the
   type does, [round] a double). [digits] as in [few_digits], for every float
   from [normal] on: if [x] rounded to them doesn't read back, no fewer do. *)
let shortest ~digits ~(max_digits : int) ~(normal : float) ~(round : float -> float) ~(back : string -> float) (x : float) =
  if x = 0. then if 1. /. x < 0. then "-0" else "0"
  else
    match few_digits ~digits ~round x with
    | Some text -> text
    | None ->
        let rec go p =
          let s = Printf.sprintf "%.*e" (p - 1) x in
          if p >= max_digits || back s = x then s else go (p + 1)
        in
        let neg, digits, n = decimal_parts (go (if Float.abs x >= normal then digits else 1)) in
        layout neg digits n

let write64 x = shortest ~digits:15 ~max_digits:17 ~normal:0x1p-1022 ~round:Fun.id ~back:float_of_string x

let write32 x =
  shortest ~digits:6 ~max_digits:9 ~normal:0x1p-126 ~round:to_f32
    ~back:(fun s -> match to_float32 s with Finite v -> v | Overflow -> Float.infinity)
    x
