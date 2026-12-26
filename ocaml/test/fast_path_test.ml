(* The quick ways give what the long ones do: floats, literals, keys, the
   fields of a record, and strings scanned eight bytes at a time. *)

open Haus

let failures = ref 0

let ok name condition =
  if not condition then begin
    incr failures;
    Printf.printf "FAIL %s\n%!" name
  end

let random = Random.State.make [| 15 |]
let below n = Random.State.int random n
let flip () = Random.State.bool random
let pick s = s.[below (String.length s)]
let text n chars = String.init n (fun _ -> pick chars)

(* ── floats ── *)

(* A decimal literal of random digits, often at the edges of the quick ways:
   6 or 7 and 15 or 16 digits, zeros at either end. *)
let random_literal () =
  let digits () = text (1 + below 17) "0012345678990" in
  let rec trimmed s = if String.length s > 1 && s.[0] = '0' then trimmed (String.sub s 1 (String.length s - 1)) else s in
  let whole = if flip () then "0" else trimmed (digits ()) in
  (if flip () then "-" else "") ^ whole ^ if flip () then "." ^ String.make (below 9) '0' ^ digits () else ""

let edges =
  [
    "0"; "-0"; "0.0"; "-0.0"; "1.0"; "10"; "0.1"; "0.10"; "0.00001"; "0.0000099"; "0.000001"; "0.0000001"; "0.00000123";
    "999999"; "9999999"; "16777217"; "999999999999999"; "9999999999999999"; "9007199254740993"; "1000000"; "1000000000000000";
    "0.999999999999999"; "0.9999999999999999"; "123456.7"; "3.14159"; "3.141593"; "1e5"; "1e-7"; "1.5e300"; "5e-324"; "4.9e-324";
    "2.2250738585072014e-308"; "2.225073858507201e-308"; "1.7976931348623157e308"; "1.17549435e-38"; "1.4e-45"; "3.4028235e38";
    "7.0064923216240854e-46"; "0.000000000000000000000000000001"; "1" ^ String.make 40 '0';
  ]

(* The spelling by its definition: the fewest digits that read back. *)
let spelled ~max_digits back x =
  let rec go p =
    let s = Printf.sprintf "%.*e" (p - 1) x in
    if p >= max_digits || back s = x then s else go (p + 1)
  in
  if x = 0. then if 1. /. x < 0. then "-0" else "0"
  else
    let neg, digits, n = Floats.decimal_parts (go 1) in
    Floats.layout neg digits n

let float32 s = match Floats.to_float32 s with Floats.Finite x -> x | Overflow -> Float.infinity
let same_bits a b = Int64.equal (Int64.bits_of_float a) (Int64.bits_of_float b)

let floats () =
  let written x =
    if Float.is_finite x then
      ok (Printf.sprintf "write64 %h" x) (Floats.write64 x = spelled ~max_digits:17 float_of_string x);
    let y = Floats.to_f32 x in
    if Float.is_finite y then ok (Printf.sprintf "write32 %h" y) (Floats.write32 y = spelled ~max_digits:9 float32 y);
    (* a double given as a Float32 *)
    if Float.is_finite x && Float.abs x < 1e30 then
      ok (Printf.sprintf "write32 of a double, %h" x) (Floats.write32 x = spelled ~max_digits:9 float32 x)
  in
  let read literal =
    let x = float_of_string literal in
    ok ("read " ^ literal) (same_bits (Floats.nearest literal) x);
    let quick = Floats.quick literal in
    ok ("read quickly " ^ literal) (Float.is_nan quick || same_bits quick x);
    written x
  in
  List.iter read edges;
  for _ = 1 to 30_000 do read (random_literal ()) done;
  for _ = 1 to 10_000 do
    written (Int64.float_of_bits (Random.State.bits64 random));
    written (Int32.float_of_bits (Random.State.bits32 random))
  done;
  for e = -323 to 308 do
    let x = float_of_string (Printf.sprintf "1e%d" e) in
    List.iter written [ x; Float.pred x; Float.succ x; -.x ]
  done;
  ok "most coordinates are read quickly" (Floats.quick "-122.4194155" = -122.4194155);
  ok "and written" (Floats.few_digits ~digits:15 ~round:Fun.id (-122.4194155) = Some "-122.4194155")

(* ── number literals ── *)

let literals () =
  for _ = 1 to 50_000 do
    let s = text (1 + below 9) (if flip () then "0123456789.-" else "00123-._eE+xb ,]a") in
    let from = below 2 in
    let stop = Number.plain_end s from (String.length s) in
    match Number.scan s from (String.length s) with
    | None -> ok ("no literal: " ^ s) (stop < 0)
    | Some l ->
        let normalized = Lazy.force l.normalized in
        let plain = l.base = 10 && String.sub s from (l.stop - from) = normalized && not (String.contains normalized 'e') in
        ok ("literal: " ^ s) (stop = if plain then l.stop else -1)
  done

(* ── strings ── *)

let characters = [| "a"; "x"; " "; "~"; "Z"; "!"; "#"; "["; "]"; "\x00"; "\x1F"; "\x7F"; "\""; "\\"; "\n"; "\r"; "\t"; "\u{80}"; "\u{85}"; "é"; "€"; "\u{2028}"; "\u{202E}"; "\u{FEFF}"; "𝄞" |]

let random_text () =
  let rarely = 1 + below 20 in
  String.concat "" (List.init (below 40) (fun _ -> if below rarely > 0 then "x" else characters.(below (Array.length characters))))

(* A string as the canonical form has it, character by character. *)
let quoted s =
  let rec go i =
    if i >= String.length s then []
    else
      let n = Utf8.length_of_lead (Char.code s.[i]) in
      let c = Utf8.decode s i in
      let one =
        match s.[i] with
        | '"' -> "\\\""
        | '\\' -> "\\\\"
        | '\n' -> "\\n"
        | '\r' -> "\\r"
        | '\t' -> "\\t"
        | _ -> if Escape.needs_u c then Printf.sprintf "\\u{%X}" c else String.sub s i n
      in
      one :: go (i + n)
  in
  "\"" ^ String.concat "" (go 0) ^ "\""

let strings () =
  (* each byte at each place of a word *)
  for c = 0 to 255 do
    for at = 0 to 7 do
      let s = String.init 8 (fun i -> if i = at then Char.chr c else 'x') in
      let plain = c < 0x80 && Escape.stops.[c] = '\000' in
      ok (Printf.sprintf "byte %d at %d" c at) (Escape.plain_word s 0 = plain && Utf8.ascii_end s 0 8 = if c < 0x80 then 8 else at)
    done
  done;
  for _ = 1 to 20_000 do
    let s = random_text () in
    let expected = quoted s in
    let b = Buffer.create 16 in
    Escape.add_string b s;
    ok ("written: " ^ expected) (Buffer.contents b = expected);
    ok ("length: " ^ expected) (Escape.string_length s = Utf8.length expected);
    let v = Parser.parse expected in
    ok ("read back: " ^ expected) (Canonical.equals v (Value.string s));
    (* columns count characters *)
    match Parser.parse (expected ^ " ?") with
    | _ -> ok "a stray character" false
    | exception Error.Haus_error e -> ok ("column after " ^ expected) (e.place = Error.At (1, Utf8.length expected + 2))
  done

(* What the parser records of a value is what the constructors do. *)
let lengths () =
  let key () = if flip () then text (1 + below 12) "abc_XY9" else random_text () in
  let rec value depth : Value.t =
    match below (if depth = 0 then 3 else 6) with
    | 0 -> Value.string (random_text ())
    | 1 -> Value.number (random_literal ())
    | 2 -> Value.variant "Tag" []
    | 3 -> Value.array (List.init (below 5) (fun _ -> value (depth - 1)))
    | 4 -> Value.variant "Some" [ value (depth - 1) ]
    | _ ->
        let keys = List.sort_uniq String.compare (List.init (below 6) (fun _ -> key ())) in
        Value.record (List.map (fun k -> (k, value (depth - 1))) keys)
  in
  for _ = 1 to 3_000 do
    let v = value 4 in
    let canonical = Canonical.canonical v in
    List.iter
      (fun style ->
        let text = Layout.write style v in
        let read = Parser.parse text in
        ok ("read back: " ^ text) (Canonical.canonical read = canonical);
        ok ("measured: " ^ text) (Value.length read = Utf8.length canonical && Value.depth read = Value.depth v);
        (* the syntax tree, laid out, against the value *)
        ok ("formatted: " ^ text) (Layout.format style text = text ^ "\n"))
      [ Layout.Minimised; Layout.Compact ];
    ok "minimised is canonical" (Layout.write Layout.Minimised v = canonical)
  done

(* ── keys ── *)

module Strings = Set.Make (String)

let kind (t : Keys.t) = match t.kept with Few _ -> "few" | Table _ -> "a table" | Sorted _ -> "sorted"

let keys () =
  let check name candidates =
    let t = Keys.create () in
    let seen = ref Strings.empty in
    List.iter
      (fun k ->
        ok (name ^ ": before") (Keys.mem t k = Strings.mem k !seen);
        ok (name ^ ": added") (Keys.add t k = not (Strings.mem k !seen));
        seen := Strings.add k !seen;
        ok (name ^ ": after") (Keys.mem t k))
      candidates;
    Strings.iter (fun k -> ok (name ^ ": all") (Keys.mem t k)) !seen;
    kind t
  in
  for n = 0 to 300 do
    ignore (check "random keys" (List.init n (fun _ -> text (below 20) "ab")))
  done;
  ok "many keys are in a table" (check "many keys" (List.init 20_000 (Printf.sprintf "key%d")) = "a table");
  (* keys whose hashes lead to one place of every table up to 1024 *)
  let rec colliding i found n =
    if n = 0 then found
    else
      let k = "k" ^ string_of_int i in
      if (Keys.hash k lsr 1) land 1023 = 0 then colliding (i + 1) (k :: found) (n - 1) else colliding (i + 1) found n
  in
  let chosen = colliding 0 [] 200 in
  ok "colliding keys are sorted" (check "colliding keys" (chosen @ chosen) = "sorted")

(* ── the fields of a record ── *)

(* Fields in the type's order, in another one, with some left out, and
   unknown ones, for few and many fields. *)
let fields () =
  let shuffled l = List.map snd (List.sort compare (List.map (fun x -> (Random.State.bits random, x)) l)) in
  List.iter
    (fun n ->
      let names = List.init n (Printf.sprintf "f%d") in
      let schema = Printf.sprintf "type R = { %s }\n" (String.concat ", " (List.map (fun f -> f ^ "?: Int") names)) in
      let r = Option.get (Schema.find (Schema.check_text schema) "R") in
      for _ = 1 to 200 do
        let rarely = 1 + below 8 in
        let some = List.filter (fun _ -> below rarely = 0) (names @ [ "g"; "f" ^ string_of_int n ]) in
        let some = if flip () then shuffled some else some in
        let known = List.filter (fun k -> List.mem k names) some in
        (match Decode.decode_value r (Value.record (List.map (fun k -> (k, Value.number "1")) some)) with
        | Ok (Decode.Rec fs) -> ok "the known fields" (List.map fst fs = known)
        | _ -> ok "decoded" false);
        (* the first wrong field is the one the error names *)
        match (Decode.decode_value r (Value.record (List.map (fun k -> (k, Value.string k)) some)), known) with
        | Ok (Decode.Rec []), [] -> ()
        | Error e, k :: _ -> ok "the first wrong field" (e.path = "$." ^ k && e.code = "type-mismatch")
        | _ -> ok "a wrong field" false
      done)
    [ 1; 5; 23; 24; 25; 26; 60 ]

let () =
  floats ();
  literals ();
  strings ();
  lengths ();
  keys ();
  fields ();
  if !failures > 0 then begin
    Printf.printf "%d failures\n" !failures;
    exit 1
  end;
  print_endline "the quick ways: ok"
