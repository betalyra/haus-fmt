(* Reading, writing and comparing take time linear in the text however deep it
   is nested (spec §7, §9.8): the same payload takes about as long inside 200
   levels as inside one or three. An operation that copies the rest of the
   value, or of the text, at each level takes many times as long, and only
   here: a document of ordinary depth hides it, and nesting without a payload
   has nothing to copy. *)

open Haus

(* How many times longer the deep value may take. The levels themselves cost a
   little; copying the payload in each gives 15 and more. *)
let most = 8.

(* How many times the two are timed; the best of each counts. *)
let tries = 8

(* The least time that counts for the shallow value, in seconds: an operation
   that shares its parts takes a few microseconds. *)
let least = 100e-6

let schema =
  Schema.check_text
    "type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >\ntype Raw = Any\n"

let repeat n s = String.concat "" (List.init n (fun _ -> s))
let ones = "[" ^ repeat 100_000 "1," ^ "1]"

(* Long lines, so that the indentation of 200 levels is little beside them.
   Copying their text costs more than reading it, as for ones copying the
   items does. *)
let lines = "[" ^ repeat 100 ("\"" ^ String.make 10_000 'x' ^ "\",") ^ "\"\"]"

(* A payload inside levels of records, arrays and variants: [opening] is
   repeated once, or [deep] times. *)
type nesting = { name : string; opening : string; closing : string; deep : int; payload : string; root : string; pretty : bool }

let nestings =
  [
    { name = "ones in arrays"; opening = "["; closing = "]"; deep = 199; payload = ones; root = "Raw"; pretty = false };
    { name = "lines in arrays"; opening = "["; closing = "]"; deep = 199; payload = lines; root = "Raw"; pretty = true };
    { name = "ones in records"; opening = "{ a: "; closing = " }"; deep = 199; payload = ones; root = "Raw"; pretty = false };
    { name = "ones in all kinds"; opening = "L([R { a: "; closing = " }])"; deep = 66; payload = "Ones(" ^ ones ^ ")"; root = "Nested"; pretty = false };
    { name = "lines in all kinds"; opening = "L([R { a: "; closing = " }])"; deep = 66; payload = "Lines(" ^ lines ^ ")"; root = "Nested"; pretty = true };
  ]

let text n levels = repeat levels n.opening ^ n.payload ^ repeat levels n.closing

(* The text with a comment at every level and in the payload. *)
let commented n levels =
  let first = String.index n.payload '[' + 1 in
  repeat levels (n.opening ^ "// level\n")
  ^ String.sub n.payload 0 first ^ " // first\n"
  ^ String.sub n.payload first (String.length n.payload - first)
  ^ repeat levels n.closing

let failures = ref 0

(* [run] on [make deep] takes at most [most] times what it takes on [make 1].
   What a run gives is kept until it is timed. *)
let check n what make run =
  let shallow = make 1 and nested = make n.deep in
  let time best input =
    let start = Unix.gettimeofday () in
    ignore (Sys.opaque_identity (run input));
    Float.min best (Unix.gettimeofday () -. start)
  in
  let rec measure i few many =
    let few = time few shallow in
    let many = time many nested in
    let ratio = many /. Float.max few least in
    if i > 1 && ratio < most then ()
    else if i < tries then measure (i + 1) few many
    else begin
      incr failures;
      Printf.printf "FAIL %s, %s: %.1f times as long at 200 levels (%.2f ms, %.2f ms)\n%!" n.name what ratio (few *. 1e3) (many *. 1e3)
    end
  in
  measure 1 infinity infinity

let in_chunks text =
  let size = 64 in
  Seq.init (((String.length text - 1) / size) + 1) (fun i -> String.sub text (i * size) (min size (String.length text - (i * size))))

let ok = function Ok x -> x | Error e -> raise (Decode.Failed e)

let every_operation n =
  let def = Option.get (Schema.find schema n.root) in
  let text = text n in
  let value levels = Parser.parse (text levels) in
  let decoded levels = ok (Decode.decode_value def (value levels)) in
  check n "parse" text Parser.parse;
  check n "stream" (fun levels -> text levels ^ ",") (fun s -> assert (Seq.length (Stream.values (in_chunks s)) = 1));
  List.iter
    (fun (name, style) ->
      (* The indentation of 200 levels before each one would be most of the text. *)
      if style <> Layout.Pretty || n.pretty then begin
        check n ("format " ^ name) (commented n) (Layout.format style);
        check n ("write " ^ name) value (Layout.write style)
      end)
    [ ("minimised", Layout.Minimised); ("compact", Layout.Compact); ("pretty", Layout.Pretty) ];
  check n "canonical" value Canonical.canonical;
  check n "hash" value Canonical.hash;
  (* Two values of the same content: one compared with itself is equal at once. *)
  let pair levels = (value levels, value levels) in
  check n "equals" pair (fun (a, b) -> assert (Canonical.equals a b));
  check n "compare" pair (fun (a, b) -> assert (Canonical.compare a b = 0));
  check n "write self-describing JSON" value (fun v -> Json_out.to_string v);
  check n "decode" value (fun v -> ok (Decode.decode_value def v));
  check n "read with the schema" text (fun s -> assert (Decode.read_text ~first:false ~hints:true def s (fun _ _ -> ()) = []));
  check n "encode" decoded (fun x -> Decode.encode def x)

let () =
  List.iter every_operation nestings;
  if !failures > 0 then exit 1;
  print_endline "deep payloads: 200 levels take the time of one"
