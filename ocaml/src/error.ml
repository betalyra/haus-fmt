(* Errors (spec §8, §17): a code of the catalogue, a message, and a place. *)

type place =
  | At of int * int  (** 1-based line and column (columns in code points) *)
  | Path of string  (** a place in a value: [$], [$[3]] *)
  | Nowhere

type t = { code : string; message : string; place : place }

exception Haus_error of t

let raise_at code line column message =
  raise (Haus_error { code; message; place = At (line, column) })

let raise_path code path message = raise (Haus_error { code; message; place = Path path })

let to_string e =
  match e.place with
  | At (l, c) -> Printf.sprintf "%s at %d:%d: %s" e.code l c e.message
  | Path p -> Printf.sprintf "%s at %s: %s" e.code p e.message
  | Nowhere -> Printf.sprintf "%s: %s" e.code e.message

(* Text quoted in a message: control, bidi and line separator characters
   escaped, at most 40 characters as shown, a cut marked with … (spec §9). *)
let max_quoted = 40

(* The next character of [s] at byte [i] as it is shown: its text and its
   width in characters, and the next byte. Bytes that aren't UTF-8 are one
   U+FFFD each (the maximal ill-formed subsequence's first byte), never raw. *)
let shown_char (s : string) i =
  let n = String.length s in
  let c = Char.code s.[i] in
  let cont k = i + k < n && Char.code s.[i + k] land 0xC0 = 0x80 in
  let byte k = Char.code s.[i + k] land 0x3F in
  let cp, len =
    if c < 0x80 then (c, 1)
    else if c >= 0xC2 && c < 0xE0 && cont 1 then (((c land 0x1F) lsl 6) lor byte 1, 2)
    else if c >= 0xE0 && c < 0xF0 && cont 1 && cont 2 then
      let v = ((c land 0x0F) lsl 12) lor (byte 1 lsl 6) lor byte 2 in
      if v < 0x800 || (v >= 0xD800 && v <= 0xDFFF) then (-1, 1) else (v, 3)
    else if c >= 0xF0 && c < 0xF5 && cont 1 && cont 2 && cont 3 then
      let v = ((c land 0x07) lsl 18) lor (byte 1 lsl 12) lor (byte 2 lsl 6) lor byte 3 in
      if v < 0x10000 || v > 0x10FFFF then (-1, 1) else (v, 4)
    else (-1, 1)
  in
  if cp < 0 then ("\xEF\xBF\xBD", 1, i + 1)
  else if cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) || (cp >= 0x202A && cp <= 0x202E) || (cp >= 0x2066 && cp <= 0x2069)
          || cp = 0x2028 || cp = 0x2029
  then
    let e = Printf.sprintf "\\u{%X}" cp in
    (e, String.length e, i + len)
  else (String.sub s i len, 1, i + len)

(* Text quoted in a message (spec §9, item 2): control, bidi and line
   separator characters escaped, bytes that aren't UTF-8 shown as U+FFFD, at
   most 40 characters as shown, a cut marked with … within those 40. Only the
   characters shown are looked at: the cost is constant whatever the text. *)
let cut_to_quote shown_char (s : string) =
  let n = String.length s in
  (* the pieces that fit in 40, and whether the text goes on after them *)
  let rec take i shown acc =
    if i >= n then (List.rev acc, shown, false)
    else
      let piece, w, next = shown_char s i in
      if shown + w > max_quoted then (List.rev acc, shown, true) else take next (shown + w) ((piece, w) :: acc)
  in
  let pieces, _, more = take 0 0 [] in
  let b = Buffer.create 48 in
  if not more then List.iter (fun (p, _) -> Buffer.add_string b p) pieces
  else begin
    (* cut: the pieces that fit in 39, then … *)
    let rec add shown = function
      | (p, w) :: rest when shown + w <= max_quoted - 1 -> Buffer.add_string b p; add (shown + w) rest
      | _ -> ()
    in
    add 0 pieces;
    Buffer.add_string b "…"
  end;
  Buffer.contents b

let quote = cut_to_quote shown_char

(* A key inside the quotes of a path (spec §15), escaped as the canonical form
   writes it, and cut as [quote] cuts. *)
let quote_key =
  cut_to_quote (fun s i ->
      let escaped e = (e, 2, i + 1) in
      match s.[i] with
      | '"' -> escaped "\\\""
      | '\\' -> escaped "\\\\"
      | '\n' -> escaped "\\n"
      | '\r' -> escaped "\\r"
      | '\t' -> escaped "\\t"
      | _ -> shown_char s i)

(* Text shown whole in a message, escaped as [quote] escapes it and never
   cut: a path a build computed itself, such as a relative import's path
   from the root (spec §13.3, "The root"), whose length its own limits
   bound. *)
let escape (s : string) =
  let n = String.length s in
  let b = Buffer.create (n + 8) in
  let rec go i =
    if i < n then begin
      let piece, _, next = shown_char s i in
      Buffer.add_string b piece;
      go next
    end
  in
  go 0;
  Buffer.contents b
