(* The memory that values and schemas hold: the words alive after a full
   collection, less those alive before. The input text isn't counted, a copy
   of it that the result keeps is. The shapes are those of fuzz/src/plain/worst-cells.ts.

   The limits are at most twice what was measured. To measure again, run this
   program: it prints what each cell holds. *)

open Haus

let characters = 1_000_000

(* A text of [piece]s in an array, and the most bytes for each of its
   characters: parsed, and decoded too. *)
type data = { name : string; schema : string; piece : string; parsed : float; decoded : float }

(* A schema at about a quarter of the load budget, its cost (spec §14, in its
   compile report), and the most bytes for each point of that. *)
type load = { name : string; schema : string; cost : int; held : float }

let join by n f = String.concat by (List.init n f)
let repeat n s = join "" n (fun _ -> s)
let sp = Printf.sprintf

let data =
  let cell name schema piece parsed decoded = { name; schema; piece; parsed; decoded } in
  [
    cell "ints" "type Root = Array Int\n" "1" 50. 50.;
    cell "any" "type Root = Array Any\n" "1" 50. 70.;
    cell "records" "type Root = Array { a: Int }\n" "{a:1}" 45. 45.;
    cell "absent" (sp "type Root = Array { %s }\n" (join ", " 1000 (sp "f%d?: Int"))) "{}" 30. 25.;
    cell "variants" "type Root = Array < A | B >\n" "A" 70. 70.;
    cell "strings" "type Root = Array String\n" "\"a\"" 25. 25.;
    cell "string" "type Root = Array String\n" (sp "\"%s\"" (String.make (characters - 5) 'a')) 2. 2.;
    cell "secrets" "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S\n" "1" 50. 240.;
    cell "operations"
      (sp "type T = closed < T Int32 >\n  by \"worst\"\n  where T(a): %s\n  ok T(1)\n  bad T(2000)\ntype Root = Array T\n"
         (join ", " 48 (sp "a + %d < 1000")))
      "T(1)" 50. 50.;
  ]

let character code =
  let b = Buffer.create 4 in
  Buffer.add_utf_8_uchar b (Uchar.of_int code);
  Buffer.contents b

let loads =
  [
    { name = "load-spreads"; cost = 4_202_432; held = 1.3;
      schema = sp "type R0 = { f0: Int }\n%stype Root = R509\n" (join "" 509 (fun i -> sp "type R%d = { ...R%d, f%d: Int }\n" (i + 1) i (i + 1))) };
    { name = "load-instances"; cost = 4_047_936; held = 2.;
      schema =
        sp "type G a = { %s }\n%stype Root = { %s }\n"
          (join ", " 1000 (sp "f%d: a"))
          (join "" 62 (fun i -> sp "type A%d = { x%d: Int }\ntype U%d = G A%d\n" i i i i))
          (join ", " 62 (fun i -> sp "u%d: U%d" i i)) };
    { name = "load-ranges"; cost = 4_234_842; held = 0.4;
      schema =
        (let ranges = join " " 30 (fun i -> sp "\"%s\"..\"%s\"" (character (0x3000 + i)) (character (0x9fff0 + i))) in
         sp "chars c = %s\n%stype Root = Int\n"
           (join " | " 9000 (fun i -> sp "\"%s\"" (character (0x4e00 + (2 * i)))))
           (join "" 14 (fun k -> sp "pattern p%d = %s c\n" k ranges))) };
    { name = "load-calls"; cost = 3_328_256; held = 0.15;
      schema =
        sp "fn f(x) = x%s\nfn pick(a, b) = a\ntype Root = closed < T String >\n  by \"worst\"\n  where T(s): pick(len(s), %s) < 9\n  ok T(\"a\")\n  bad T(\"%s\")\n"
          (repeat 50 " + 1") (join " + " 1000 (sp "f(%d)")) (String.make 20 'a') };
  ]

let in_use () =
  Gc.compact ();
  (Gc.stat ()).live_words * (Sys.word_size / 8)

let failures = ref 0

let check what bytes size most =
  let each = float_of_int bytes /. float_of_int size in
  if each > most then incr failures;
  Printf.printf "%s%s: %.4f bytes, at most %g\n%!" (if each > most then "FAIL " else "") what each most

let check_data { name; schema; piece; parsed; decoded } =
  let text = sp "[%s]" (repeat ((characters - 2) / (String.length piece + 1)) (piece ^ ",")) in
  let root = Option.get (Schema.find (Schema.check_text schema) "Root") in
  let decode text =
    match Decode.decode_value root (Parser.parse text) with
    | Ok x -> x
    | Error e -> failwith (name ^ ": " ^ e.code)
  in
  ignore (decode (sp "[%s]" piece));
  let before = in_use () in
  let value = Parser.parse text in
  check (name ^ " parsed") (in_use () - before) (String.length text) parsed;
  ignore (Sys.opaque_identity value);
  (* The decoded value alone, with the parts of the parsed one that it keeps. *)
  let before = in_use () in
  let x = decode text in
  check (name ^ " decoded") (in_use () - before) (String.length text) decoded;
  ignore (Sys.opaque_identity (x, root, text))

let check_load { name; schema; cost; held } =
  ignore (Schema.check_text schema);
  let before = in_use () in
  let c = Schema.check_text schema in
  check name (in_use () - before) cost held;
  ignore (Sys.opaque_identity (c, schema))

let () =
  List.iter check_data data;
  List.iter check_load loads;
  if !failures > 0 then exit 1
