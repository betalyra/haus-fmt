(* Number literals (grammar.ebnf `number`, spec §2, §3): scanning,
   normalizing and the limits measured on them. *)

type literal = {
  stop : int;  (** index after the literal *)
  normalized : string Lazy.t;
      (** the normalized literal of spec §2. For a hex or binary literal it is
          converted to decimal (32 bits a pass, [to_decimal]) when forced: only
          after the literal's limits are checked (spec §7, "Work") *)
  hex_digits : int;  (** hex digits of a hex literal (its `_` not counted), else 0 *)
  base : int;  (** 16 or 2 for a hex or binary literal, else 10 *)
  significant : int;  (** digits of a hex or binary literal after its leading zeros *)
  exponent : string;  (** the exponent's digits without leading zeros ("" for none or zero) *)
}

let is_digit c = c >= '0' && c <= '9'
let is_hex c = is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
let is_bin c = c = '0' || c = '1'

(* A character that may not follow a number directly. *)
let is_follow c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || is_digit c || c = '_' || c = '.'

(* Digits converted from base 16 or 2 to decimal (big integers, base 10^9
   limbs). The digits are taken 32 bits at a time (8 hex or 32 binary
   digits): each pass multiplies every limb by 2^32 and adds the chunk, so a
   literal of d digits takes d/8 (hex) passes, not d (spec §7, "Work": never
   digit by digit). A limb times 2^32 plus the carry stays below
   10^9 * 2^32 + 2^32 < 2^62, within OCaml's 63-bit ints. *)
let to_decimal base (digits : string) =
  let limb = 1_000_000_000 in
  let bits = if base = 16 then 4 else 1 in
  let per_chunk = 32 / bits in
  let len = String.length digits in
  (* at most ceil (len * bits / 29.89) limbs (10^9 > 2^29.89) *)
  let a = Array.make (((len * bits) / 29) + 2) 0 in
  let n = ref 1 in
  let value c =
    if is_digit c then Char.code c - 48 else if c >= 'a' then Char.code c - 87 else Char.code c - 55
  in
  let pos = ref 0 in
  while !pos < len do
    (* the first chunk takes what is left over, so the others are whole *)
    let k = if !pos = 0 && len mod per_chunk <> 0 then len mod per_chunk else per_chunk in
    let chunk = ref 0 in
    for j = !pos to !pos + k - 1 do
      chunk := (!chunk lsl bits) lor value (String.unsafe_get digits j)
    done;
    pos := !pos + k;
    let shift = k * bits in
    let carry = ref !chunk in
    for i = 0 to !n - 1 do
      let x = (Array.unsafe_get a i lsl shift) + !carry in
      let q = x / limb in
      Array.unsafe_set a i (x - (q * limb));
      carry := q
    done;
    while !carry > 0 do
      a.(!n) <- !carry mod limb;
      carry := !carry / limb;
      incr n
    done
  done;
  let out = Bytes.make (!n * 9) '0' in
  for i = 0 to !n - 1 do
    let v = ref a.(i) in
    let p = ref ((!n - i) * 9) in
    while !v > 0 do
      decr p;
      Bytes.unsafe_set out !p (Char.unsafe_chr (48 + (!v mod 10)));
      v := !v / 10
    done
  done;
  let z = ref 0 in
  while !z < Bytes.length out - 1 && Bytes.get out !z = '0' do incr z done;
  Bytes.sub_string out !z (Bytes.length out - !z)

(* The end of the decimal digits from [i] on, before [stop]. *)
let rec digits_end s i stop = if i < stop && is_digit (String.unsafe_get s i) then digits_end s (i + 1) stop else i

(* The end of the literal at [i], if it is a normalized one without an
   exponent, as most are, and -1 if it is another one or none. *)
let plain_end s i stop =
  let first = if i < stop && s.[i] = '-' then i + 1 else i in
  let point = digits_end s first stop in
  if point = first || (s.[first] = '0' && point > first + 1) then -1
  else
    let fraction = point < stop && s.[point] = '.' in
    let last = if fraction then digits_end s (point + 1) stop else point in
    if (fraction && last = point + 1) || (last < stop && is_follow s.[last]) then -1 else last

(* Scans a literal at [i] of [s], reading before [stop]. [None] when the text
   there is no number literal (`invalid-number`). *)
let scan (s : string) (i : int) (stop : int) : literal option =
  let at j = if j < stop then s.[j] else '\000' in
  let has j = j < stop in
  (* [d] ("_"? [d])*: returns the end and the digits without `_` *)
  let run ok j =
    if not (has j && ok s.[j]) then None
    else begin
      let b = Buffer.create 16 in
      Buffer.add_char b s.[j];
      let j = ref (j + 1) in
      let continue = ref true in
      while !continue do
        if has !j && ok s.[!j] then (Buffer.add_char b s.[!j]; incr j)
        else if has !j && s.[!j] = '_' && has (!j + 1) && ok s.[!j + 1] then (
          Buffer.add_char b s.[!j + 1];
          j := !j + 2)
        else continue := false
      done;
      Some (!j, Buffer.contents b)
    end
  in
  let neg = has i && s.[i] = '-' in
  let j = if neg then i + 1 else i in
  let sign = if neg then "-" else "" in
  let finish j lit = if has j && is_follow s.[j] then None else Some { lit with stop = j } in
  if not (has j && is_digit s.[j]) then None
  else if s.[j] = '0' && (at (j + 1) = 'x' || at (j + 1) = 'b') then begin
    let hex = at (j + 1) = 'x' in
    match run (if hex then is_hex else is_bin) (j + 2) with
    | None -> None
    | Some (k, digits) ->
        let base = if hex then 16 else 2 in
        let z = ref 0 in
        while !z < String.length digits && digits.[!z] = '0' do incr z done;
        finish k
          {
            stop = k;
            normalized = lazy (sign ^ to_decimal base digits);
            hex_digits = (if hex then String.length digits else 0);
            base;
            significant = String.length digits - !z;
            exponent = "";
          }
  end
  else begin
    let int_part =
      if s.[j] = '0' then Some (j + 1, "0")
      else match run is_digit j with None -> None | Some r -> Some r
    in
    match int_part with
    | None -> None
    | Some (k, int_digits) -> (
        let frac =
          if at k = '.' then match run is_digit (k + 1) with None -> None | Some (k2, d) -> Some (k2, "." ^ d)
          else Some (k, "")
        in
        match frac with
        | None -> None
        | Some (k, frac_digits) -> (
            let exp =
              if at k = 'e' || at k = 'E' then
                let k1 = k + 1 in
                let esign, k1 =
                  if at k1 = '+' then ("", k1 + 1) else if at k1 = '-' then ("-", k1 + 1) else ("", k1)
                in
                match run is_digit k1 with
                | None -> None
                | Some (k2, d) ->
                    let z = ref 0 in
                    while !z < String.length d && d.[!z] = '0' do incr z done;
                    let d = String.sub d !z (String.length d - !z) in
                    if d = "" then Some (k2, "e0", "") else Some (k2, "e" ^ esign ^ d, d)
              else Some (k, "", "")
            in
            match exp with
            | None -> None
            | Some (k, exp_text, exp_digits) ->
                finish k
                  {
                    stop = k;
                    normalized = Lazy.from_val (sign ^ int_digits ^ frac_digits ^ exp_text);
                    hex_digits = 0;
                    base = 10;
                    significant = 0;
                    exponent = exp_digits;
                  }))
  end

(* Whether the decimal form of a hex or binary literal certainly has more
   than [n] digits, [base]^(significant-1) >= 10^n, decided without
   converting it. *)
let surely_longer (l : literal) n =
  l.base <> 10 && l.significant > 0
  && Float.of_int (l.significant - 1) *. Float.log10 (Float.of_int l.base) >= Float.of_int n +. 1e-6

(* Whether exponent digits (no leading zeros) exceed [max]. *)
let exponent_exceeds digits max =
  let m = string_of_int max in
  String.length digits > String.length m
  || (String.length digits = String.length m && String.compare digits m > 0)

(* Whether [s] is a normalized literal without an exponent. *)
let is_plain s =
  let n = String.length s in
  plain_end s 0 n = n

(* The normalized literal of a number built from [text] (spec §7, "Values
   built in code": the limits checked on the normalized literal), or the
   error's code: `invalid-number` when [text] isn't a literal. A hex or
   binary literal whose decimal form is certainly too long is refused before
   it is converted. *)
let normalize ?(max_length = 1000) ?(max_exponent = 6144) text : (string, string) result =
  if is_plain text then if String.length text > max_length then Error "number-too-long" else Ok text
  else
    match scan text 0 (String.length text) with
    | Some l when l.stop = String.length text ->
        if surely_longer l max_length then Error "number-too-long"
        else
          let n = Lazy.force l.normalized in
          if String.length n > max_length then Error "number-too-long"
          else if exponent_exceeds l.exponent max_exponent then Error "exponent-too-large"
          else Ok n
    | _ -> Error "invalid-number"

(* The exponent digits of a normalized literal ("" when it has none). *)
let exponent_of_normalized n =
  match String.index_opt n 'e' with
  | None -> ""
  | Some i ->
      let d = String.sub n (i + 1) (String.length n - i - 1) in
      let d = if String.length d > 0 && d.[0] = '-' then String.sub d 1 (String.length d - 1) else d in
      if d = "0" then "" else d
