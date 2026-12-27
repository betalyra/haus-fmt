(* The `package.json` beside a package (spec/packages.md §4): JSON read only
   for the "version" string of its top-level object. *)

let is_digit c = c >= '0' && c <= '9'

(* The version, or [None] for one that is no string and for a text that is no
   JSON or no object. The containers open at a place are a list, so that no
   nesting takes the call stack. Raises nothing. *)
let version (text : string) : string option =
  let n = String.length text in
  let i = ref 0 in
  let peek () = if !i < n then text.[!i] else '\000' in
  let next () = if !i >= n then raise Exit; incr i; text.[!i - 1] in
  let rec ws () = match peek () with ' ' | '\t' | '\n' | '\r' -> incr i; ws () | _ -> () in
  let expect c = ws (); if next () <> c then raise Exit in
  let hex4 () =
    let digit acc c =
      let v = match c with '0' .. '9' -> Char.code c - 48 | 'a' .. 'f' -> Char.code c - 87 | 'A' .. 'F' -> Char.code c - 55 | _ -> raise Exit in
      (16 * acc) + v
    in
    let a = digit 0 (next ()) in let b = digit a (next ()) in let c = digit b (next ()) in
    digit c (next ())
  in
  let string () =
    expect '"';
    let b = Buffer.create 16 in
    let add = Buffer.add_utf_8_uchar b in
    (* after `\u`; an unpaired surrogate, which JSON allows, is U+FFFD *)
    let rec unicode u =
      let paired = u land 0xFC00 = 0xD800 && !i + 1 < n && text.[!i] = '\\' && text.[!i + 1] = 'u' in
      if paired then begin
        i := !i + 2;
        let low = hex4 () in
        if low land 0xFC00 = 0xDC00 then add (Uchar.of_int (0x10000 + ((u land 0x3FF) lsl 10) + (low land 0x3FF)))
        else (add Uchar.rep; unicode low)
      end
      else add (if Uchar.is_valid u then Uchar.of_int u else Uchar.rep)
    in
    let rec go () =
      match next () with
      | '"' -> Buffer.contents b
      | '\\' ->
          (match next () with
          | ('"' | '\\' | '/') as c -> Buffer.add_char b c
          | 'b' -> Buffer.add_char b '\b'
          | 'f' -> Buffer.add_char b '\012'
          | 'n' -> Buffer.add_char b '\n'
          | 'r' -> Buffer.add_char b '\r'
          | 't' -> Buffer.add_char b '\t'
          | 'u' -> unicode (hex4 ())
          | _ -> raise Exit);
          go ()
      | c when c < ' ' -> raise Exit
      | c -> Buffer.add_char b c; go ()
    in
    go ()
  in
  let number () =
    let digits () =
      if not (is_digit (peek ())) then raise Exit;
      while is_digit (peek ()) do incr i done
    in
    if peek () = '-' then incr i;
    if peek () = '0' then incr i else digits ();
    if peek () = '.' then (incr i; digits ());
    if peek () = 'e' || peek () = 'E' then begin
      incr i;
      if peek () = '+' || peek () = '-' then incr i;
      digits ()
    end
  in
  let word w =
    let len = String.length w in
    if !i + len > n || String.sub text !i len <> w then raise Exit;
    i := !i + len
  in
  let found = ref None and key = ref "" in
  let rec value inside =
    ws ();
    match peek () with
    | '"' -> let s = string () in after inside (Some s)
    | '{' -> incr i; ws (); if peek () = '}' then (incr i; after inside None) else member (`Object :: inside)
    | '[' -> incr i; ws (); if peek () = ']' then (incr i; after inside None) else value (`Array :: inside)
    | c ->
        (match c with 't' -> word "true" | 'f' -> word "false" | 'n' -> word "null" | _ -> number ());
        after inside None
  and member inside =
    let k = string () in
    (match inside with [ _ ] -> key := k | _ -> ());
    expect ':';
    value inside
  (* after a value, the string [s] if it is one; the last of two versions counts *)
  and after inside s =
    (match inside with [ `Object ] when !key = "version" -> found := s | _ -> ());
    ws ();
    match inside with
    | [] -> if !i < n then raise Exit
    | container :: outside -> (
        match (next (), container) with
        | ',', `Object -> member inside
        | ',', `Array -> value inside
        | '}', `Object | ']', `Array -> after outside None
        | _ -> raise Exit)
  in
  try
    ws ();
    if Utf8.first_invalid text <> None || peek () <> '{' then raise Exit;
    value [];
    !found
  with Exit -> None
