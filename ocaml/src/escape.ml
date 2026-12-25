(* Writing strings, keys and byte strings (spec §11, §12). *)

let is_word_char = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false
let is_tag s = String.length s > 0 && (match s.[0] with 'A' .. 'Z' -> true | _ -> false) && String.for_all is_word_char s
let is_ident s = String.length s > 0 && (match s.[0] with 'a' .. 'z' | '_' -> true | _ -> false) && String.for_all is_word_char s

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

(* Where the bytes from [i] on that [stops] doesn't have end, before [stop]. *)
let run_end stops s i stop =
  let i = ref i in
  while !i < stop && String.unsafe_get stops (Char.code (String.unsafe_get s !i)) = '\000' do incr i done;
  !i

(* The characters of [s] from [from] to [upto] as a "…" string has them, with
   the fewest escapes. [s] is UTF-8, and the ends are not inside a character. *)
let add_part b s from upto =
  let i = ref from in
  while !i < upto do
    let next = run_end stops s !i upto in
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
  let count = ref 2 and i = ref 0 in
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
      i := !i + Utf8.length_of_lead (Char.code c)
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
