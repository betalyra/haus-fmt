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

(* A normalized literal rounded to binary64. *)
let to_float64 (lit : string) : rounded =
  let x = float_of_string lit in
  if Float.is_finite x then Finite x else Overflow

(* A normalized literal rounded to binary32, directly from its decimal: the
   double nearest to it rounds to the right binary32 value unless it lies
   exactly halfway between two of them, where the decimal decides. *)
let to_float32 (lit : string) : rounded =
  let neg, digits, n = decimal_parts lit in
  let d = float_of_string lit in
  let sign v = if neg then -.v else v in
  let mag = Float.abs d in
  let decide lo hi mid =
    (* the decimal's magnitude against the halfway point [mid] *)
    let c = compare_mag (digits, n) (let _, md, mn = decimal_parts (exact mid) in (md, mn)) in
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

(* The fewest digits that read back as [x] ([back] rounds a literal as the
   type does). *)
let shortest ~(max_digits : int) ~(back : string -> float) (x : float) =
  if x = 0. then if 1. /. x < 0. then "-0" else "0"
  else begin
    let rec go p =
      let s = Printf.sprintf "%.*e" (p - 1) x in
      if p >= max_digits || back s = x then s else go (p + 1)
    in
    let s = go 1 in
    let neg, digits, n = decimal_parts s in
    layout neg digits n
  end

let write64 x = shortest ~max_digits:17 ~back:float_of_string x

let write32 x =
  shortest ~max_digits:9 ~back:(fun s -> match to_float32 s with Finite v -> v | Overflow -> Float.infinity) x
