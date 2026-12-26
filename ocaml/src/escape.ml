(* Writing strings, keys and byte strings (spec §11, §12). *)

let is_word_char = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false

(* Where the bytes from [i] on that [stops] doesn't have end, before [stop]. *)
let run_end stops s i stop =
  let i = ref i in
  while !i < stop && String.unsafe_get stops (Char.code (String.unsafe_get s !i)) = '\000' do incr i done;
  !i

let word_stops = String.init 256 (fun i -> if is_word_char (Char.chr i) then '\000' else '\001')

(* Where the characters [A-Za-z0-9_] from [i] on end, before [stop]. *)
let word_end s i stop = run_end word_stops s i stop

let is_word s = word_end s 0 (String.length s) = String.length s
let is_tag s = String.length s > 0 && (match s.[0] with 'A' .. 'Z' -> true | _ -> false) && is_word s
let is_ident s = String.length s > 0 && (match s.[0] with 'a' .. 'z' | '_' -> true | _ -> false) && is_word s

(* Characters written as \u{…} in every string: control characters, bidi
   controls and the line and paragraph separators. *)
let needs_u cp = Utf8.is_control cp || Utf8.is_bidi cp || cp = 0x2028 || cp = 0x2029

let add_u b cp = Buffer.add_string b (Printf.sprintf "\\u{%X}" cp)

(* The bytes at which a character may start that a "…" string writes with an
   escape. The others are written as they are. *)
let stops =
  String.init 256 (fun i ->
      match Char.chr i with
      | '"' | '\\' | '\x7F' | '\xC2' | '\xE2' -> '\001'
      | c when c < ' ' -> '\001'
      | _ -> '\000')

(* Whether the eight bytes from [i] on are ASCII characters that [stops]
   doesn't have. In each byte the top bit is set by one that isn't: below a
   space, a quote, a backslash, from 0x7F on. (A borrow or a carry reaches a
   byte only from one that sets it.) *)
let[@inline] plain_word s i =
  let open Int64 in
  let w = Utf8.word s i in
  let ones = 0x0101010101010101L in
  let below_space = sub w 0x2020202020202020L in
  let quote = sub (logxor w 0x2222222222222222L) ones in
  let backslash = sub (logxor w 0x5C5C5C5C5C5C5C5CL) ones in
  let high = logor w (add w ones) in
  equal (logand (logor (logor below_space quote) (logor backslash high)) 0x8080808080808080L) 0L

(* Where the words of plain characters from [i] on end, before [stop]. Less
   than a word before it, the last word may overlap the one before. *)
let plain_words_end s i stop =
  let next = ref i in
  while !next + 8 <= stop && plain_word s !next do next := !next + 8 done;
  if !next > i && stop - !next < 8 && plain_word s (stop - 8) then stop else !next

(* The characters of [s] from [from] to [upto] as a "…" string has them, with
   the fewest escapes. [s] is UTF-8, and the ends are not inside a character. *)
let add_part b s from upto =
  let i = ref from in
  while !i < upto do
    let next = run_end stops s (plain_words_end s !i upto) upto in
    if next > !i then Buffer.add_substring b s !i (next - !i);
    i := next;
    if next < upto then begin
      let size = Utf8.length_of_lead (Char.code s.[next]) in
      (match s.[next] with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | _ ->
          let cp = Utf8.decode s next in
          if needs_u cp then add_u b cp else Buffer.add_substring b s next size);
      i := next + size
    end
  done

let add_string b (s : string) =
  Buffer.add_char b '"';
  add_part b s 0 (String.length s);
  Buffer.add_char b '"'

(* A key: bare when it is an identifier, else a string. *)
let add_key b k = if is_ident k then Buffer.add_string b k else add_string b k

(* How many characters [add_string] writes. *)
let string_length s =
  let n = String.length s in
  let i = ref (plain_words_end s 0 n) in
  let count = ref (2 + !i) in
  while !i < n do
    let c = String.unsafe_get s !i in
    if String.unsafe_get stops (Char.code c) = '\000' then begin
      if Char.code c land 0xC0 <> 0x80 then incr count;
      incr i
    end
    else begin
      (match c with
      | '"' | '\\' | '\n' | '\r' | '\t' -> count := !count + 2
      | _ ->
          let cp = Utf8.decode s !i in
          count := !count + if not (needs_u cp) then 1 else if cp < 0x10 then 5 else if cp < 0x100 then 6 else 8);
      let next = !i + Utf8.length_of_lead (Char.code c) in
      i := plain_words_end s next n;
      count := !count + !i - next
    end
  done;
  !count

let key_length k = if is_ident k then String.length k else string_length k

let hex_digit n = "0123456789abcdef".[n]

(* The bytes of [s] from [from] to [upto] as lowercase hex digits. *)
let add_hex b s from upto =
  for i = from to upto - 1 do
    let c = Char.code (String.unsafe_get s i) in
    Buffer.add_char b (hex_digit (c lsr 4));
    Buffer.add_char b (hex_digit (c land 15))
  done

let separator_stops = String.init 256 (fun i -> if i = 0xE2 then '\001' else '\000')

let starts_separator s i =
  s.[i] = '\xE2' && i + 2 < String.length s && s.[i + 1] = '\x80' && (s.[i + 2] = '\xA8' || s.[i + 2] = '\xA9')

(* A part of the source of a scalar, with raw U+2028 and U+2029 written as
   escapes (spec §11). *)
let add_spelling b s from upto =
  let i = ref from in
  while !i < upto do
    let next = run_end separator_stops s !i upto in
    Buffer.add_substring b s !i (next - !i);
    i := next;
    if next < upto then
      if starts_separator s next then begin
        add_u b (if s.[next + 2] = '\xA8' then 0x2028 else 0x2029);
        i := next + 3
      end
      else begin
        Buffer.add_char b s.[next];
        incr i
      end
  done
