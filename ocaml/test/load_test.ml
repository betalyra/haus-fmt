(* Tests of loading schemas (spec §14, "The compiled schema and its cost"):
   what instances and spreads give, that loading takes time linear in the
   text and the load cost and no stack, the warnings, and the matching of
   patterns with many live captures. *)

open Haus

let passed = ref 0 and failures = ref 0

let ok name b =
  if b then incr passed
  else begin
    incr failures;
    Printf.printf "FAIL %s\n%!" name
  end

let load text = match Schema.check_text text with c -> Ok c | exception Error.Haus_error e -> Error e.code
let code text = match load text with Ok _ -> "ok" | Error c -> c
let lines n f = String.concat "\n" (List.init n f) ^ "\n"
let join sep n f = String.concat sep (List.init n f)

let decodes schema ty value =
  match load schema with
  | Error c -> print_endline c; false
  | Ok c -> Result.is_ok (Decode.decode_value (Option.get (Schema.find c ty)) (Parser.parse value))

let rule ?(before = "") ?(name = "T") conditions =
  Printf.sprintf "%stype %s = closed < %s String >\n  by \"test\"\n  where %s(s): %s\n  ok %s(\"\")\n  bad %s(\"\")\n" before name name name conditions name name

(* ── instances and spreads ── *)

let instances () =
  let p = "type L a = { v: a }\ntype P a = { x: L { y: a }, z: a, w: L < A a | B > }\ntype R = P Int\n" in
  ok "a parameter used again after a record argument that holds it" (decodes p "R" "{ x: { v: { y: 1 } }, z: 2, w: { v: A(3) } }");
  ok "... of which each instance has its own"
    (not (decodes (p ^ "type S = { a: P Int, b: P String }") "S" "{ a: { x: { v: { y: 1 } }, z: 2, w: { v: B } }, b: { x: { v: { y: 1 } }, z: \"\", w: { v: B } } }"));
  ok "an instance that leads back to itself through a record argument"
    (decodes "type L a = < C a (L { y: Int }) | N >\ntype R = L Int\n" "R" "C(1, C({ y: 1 }, C({ y: 2 }, N)))");
  ok "a spread of a generic type through an alias"
    (decodes "type Page a = { items: Array a }\ntype C = Page Int\ntype D = closed { ...C, n: Int }\n" "D" "{ items: [1, 2], n: 3 }");
  ok "a field that a spread copies twice" (code "type A = { x: Int }\ntype B = { ...A, ...A }" = "duplicate-field");
  ok "names of other languages are plain names"
    (decodes "type T = closed { constructor: Int, __proto__: Int, type: Int, val: Int }" "T" "{ __proto__: 1, constructor: 2, val: 3, type: 4 }");
  ok "keys are found in any order, and unknown ones aren't"
    (let schema = "type T = closed { " ^ join ", " 100 (Printf.sprintf "f%d: Int") ^ " }" in
     decodes schema "T" ("{ " ^ join ", " 100 (fun i -> Printf.sprintf "f%d: 1" (99 - i)) ^ " }")
     && not (decodes schema "T" ("{ " ^ join ", " 100 (fun i -> Printf.sprintf "f%d: 1" (100 - i)) ^ " }")));
  ok "4 Secrets around one another load, 5 don't"
    (code ("type S = " ^ join "" 4 (fun _ -> "Secret (") ^ "Int" ^ String.make 4 ')') = "ok"
    && code (lines 4 (fun i -> Printf.sprintf "type S%d = Secret S%d" (i + 1) i) ^ "type S0 = Int\n") = "ok"
    && code (lines 5 (fun i -> Printf.sprintf "type S%d = Secret S%d" (i + 1) i) ^ "type S0 = Int\n") = "type-too-deep")

(* ── the work of loading ── *)

let dead_spreads empty start spread last n =
  Printf.sprintf "type E = %s\ntype G a = %s%s%s\n" empty start (join "" n (fun _ -> spread)) last
  ^ lines n (fun i -> Printf.sprintf "type A%d = G B%d\ntype B%d = Int" i i i)

(* Shapes with one big part, and with many small parts of two kinds. *)
let shapes =
  [
    ("definitions on one line", fun n -> join " " n (Printf.sprintf "type A%d = { x: Int }"));
    ("a chain of aliases, spread many times",
      fun n -> lines n (fun i -> Printf.sprintf "type A%d = A%d" i (i + 1)) ^ Printf.sprintf "type A%d = { x: Int }\n" n
        ^ lines n (fun i -> Printf.sprintf "type R%d = { ...A0, y: Int }" i));
    ("records written inside one type", fun n -> "type R = < " ^ join " | " n (Printf.sprintf "C%d { _tag: Int }") ^ " >");
    ("a long name in many spreads",
      fun n -> Printf.sprintf "type R0 = { %s: Int }\n" (String.make n 'x') ^ lines n (fun i -> Printf.sprintf "type R%d = { ...R0 }" (i + 1)));
    ("a chain of instances", fun n -> "type G0 a = { x: a }\n" ^ lines (n - 1) (fun i -> Printf.sprintf "type G%d a = G%d (Array a)" (i + 1) i) ^ Printf.sprintf "type R = G%d Int\n" (n - 1));
    ("deprecated uses", fun n -> "@deprecated type A = Int type R = { " ^ join ", " n (Printf.sprintf "f%d: A") ^ " }");
    ("a length for each capture",
      fun n -> rule (join ", " n (Printf.sprintf "len(s) <= %d") ^ ", " ^ join ", " n (Printf.sprintf "s is {c%d: lower}")));
    ("a function for each condition", fun n -> rule ~before:(lines n (fun i -> Printf.sprintf "fn f%d(x) = x + %d" i i)) (join ", " n (Printf.sprintf "f%d(1) > 0")));
    ("a chain of functions", fun n -> rule ~before:("fn f0(x) = x\n" ^ lines n (fun i -> Printf.sprintf "fn f%d(x) = f%d(x)" (i + 1) i)) (Printf.sprintf "f%d(len(s)) >= 0" n));
    ("a chain of patterns", fun n -> "pattern p0 = \"a\"\n" ^ lines n (fun i -> Printf.sprintf "pattern p%d = p%d" (i + 1) i));
    ("patterns with captures and conditions", fun n -> lines n (Printf.sprintf "pattern p%d = {c: lower} where len(c) == 1"));
    ("a type with many clauses",
      fun n -> "type T = < " ^ join " | " n (Printf.sprintf "C%d Int8") ^ " >\n by \"x\"\n" ^ lines n (Printf.sprintf " where C%d(n): n > 0") ^ " ok C0(1)\n bad C1(1)\n");
    ("a binder of many names",
      fun n -> let ones = join ", " n (fun _ -> "1") in
        "type T = closed < T" ^ join "" n (fun _ -> " Int8") ^ " >\n by \"x\"\n where T(" ^ join ", " n (Printf.sprintf "n%d") ^ "): n1 > 0\n ok T(" ^ ones ^ ")\n bad T(" ^ ones ^ ")\n");
    ("instances of a type with spreads of no field", dead_spreads "{}" "{ " "...E, " "x: a }");
    ("instances of a type with spreads of no case", dead_spreads "< >" "< " "...E | " "X a >");
    ("parameters, each in a case of its own",
      fun n -> "type G " ^ join " " n (Printf.sprintf "p%d") ^ " = < " ^ join " | " n (fun i -> Printf.sprintf "C%d p%d" i i) ^ " >");
    ("calls of a function with a long name, in an argument that isn't needed",
      fun n -> let g = String.make n 'g' in
        rule ~before:(Printf.sprintf "fn %s(x) = x\nfn h(x) = %s(x)\nfn f(x) = 1\n" g g) ("f(" ^ join " + " n (Printf.sprintf "h(%d)") ^ ") == 1"));
    ("parts repeated no times", fun n -> rule ("s is " ^ join " " n (fun _ -> "(\"a\" \"b\"*200)*0")));
    ("integer captures inside each other",
      fun n -> rule ("s is " ^ join "" 100 (Printf.sprintf "{c%d: ") ^ join " " n (fun _ -> "\"1\"") ^ join "" 100 (fun _ -> " in 0..9}")));
    ("sets of characters", fun n -> "chars c0 = \"a\"\n" ^ lines n (fun i -> Printf.sprintf "chars c%d = c%d | \"b\"" (i + 1) i));
  ]

let time text =
  let start = Sys.time () in
  ignore (load text);
  Sys.time () -. start

let linear () =
  List.iter
    (fun (name, shape) ->
      (* 16 times the size takes about 16 times as long, quadratic 256 times; the least of a few runs *)
      let least text = List.fold_left min infinity (List.init 3 (fun _ -> time text)) in
      let small = least (shape 625) and large = least (shape 10_000) in
      ok (Printf.sprintf "%s: linear (%.4f s, then %.4f s)" name small large) (large < 0.02 || large < 64. *. small))
    shapes

(* Nothing follows the input's references or lengths on the stack. *)
let stack () =
  let before = Gc.get () in
  Gc.set { before with stack_limit = 65536 };
  List.iter
    (fun (name, shape) ->
      ok (name ^ ": with a small stack") (match load (shape 40_000) with Ok _ | Error _ -> true | exception Stack_overflow -> false))
    shapes;
  Gc.set before

let budget () =
  let records n = "type R0 = { f0: Int }\n" ^ lines n (fun i -> Printf.sprintf "type R%d = { ...R%d, f%d: Int }" (i + 1) i (i + 1)) in
  ok "a schema that costs far too much is refused at once" (code (records 20_000) = "schema-too-large" && time (records 20_000) < 0.5);
  let doubling = "type G0 a = { x: a }\n" ^ lines 60 (fun i -> Printf.sprintf "type G%d a = { l: G%d { p: a }, r: G%d { q: a } }" (i + 1) i i) ^ "type R = G60 Int\n" in
  ok "so are instances that double at each step" (code doubling = "schema-too-large" && time doubling < 2.);
  ok "a pattern of 2^40 copies" (code (rule "s is (\"a\"*1099511627776)*1099511627776") = "schema-too-large");
  List.iter
    (fun (name, pattern) ->
      ok (name ^ " counts before it is made (rules.md §7.3)") (code (rule ("s is " ^ pattern)) = "schema-too-large" && time (rule ("s is " ^ pattern)) < 0.5))
    [
      ("a count in p*0", "(\"a\"*0..99999999999)*0 \"x\"");
      ("a long literal in p*0", "(\"" ^ String.make 1_000_000 'a' ^ "\")*0 \"x\"");
      ("a part repeated no times, 4,000 times", join " " 4000 (fun _ -> "(\"a\"*255 \"a\"*255 \"a\"*255 \"a\"*255)*0"));
    ];
  let zero = rule "s is (\"a\"*0..200)*0 \"x\"" in
  ok "p*0 reads nothing" (decodes zero "T" "T(\"x\")" && not (List.exists (fun s -> decodes zero "T" ("T(\"" ^ s ^ "\")")) [ ""; "a"; "ax" ]))

(* ── the meter (spec §14) ── *)

let meter () =
  let with_steps n f =
    Load_cost.fixed_steps := Some n;
    Fun.protect ~finally:(fun () -> Load_cost.fixed_steps := None) f
  in
  let small = "type E = {}\ntype G a = { ...E, x: a }\ntype A = G Int\n" ^ rule "s is lower*0..3, len(s) > 0" in
  ok "a small schema loads in few steps" (with_steps 1000 (fun () -> code small) = "ok");
  let no = "fn no(x) = 1\nfn f(x) = x + 1\n" in
  List.iter
    (fun (name, text) -> ok ("the meter counts " ^ name) (code text = "ok" && with_steps 1000 (fun () -> code text) = "step-budget"))
    [
      ("names", "type A = { " ^ join ", " 400 (Printf.sprintf "f%d: Int") ^ " }");
      ("spreads", "type E = {}\ntype A = { " ^ join ", " 500 (fun _ -> "...E") ^ " }");
      ("instances", "type G a = { x: a, y: a }\n" ^ lines 100 (fun i -> Printf.sprintf "type A%d = G B%d type B%d = Int" i i i));
      ("terms", rule ~before:no ("no(f(len(s))" ^ join "" 300 (fun _ -> " + 1") ^ ") == 1"));
      ("calls", rule ~before:no ("no(" ^ join " + " 150 (Printf.sprintf "f(%d)") ^ ") == 1"));
      ("character sets", "chars c = " ^ join " | " 200 (fun i -> Printf.sprintf "\"\\u{%X}\"" (0x4E00 + (2 * i))) ^ "\ntype T = Int");
      ("named patterns", rule ~before:"pattern p = \"a\"\n" ("s is p " ^ join " " 1200 (fun _ -> "\"\"")));
      ("positions", rule "s is \"b\"*0..400");
      ("ambiguity", rule "s is lower* \"a\" lower*30");
      ("examples", rule "len(s) == 0" ^ join "" 1100 (fun _ -> " ok T(\"\")"));
    ];
  let place text = with_steps 400 (fun () -> match Schema.check_text text with _ -> None | exception Error.Haus_error e -> Some (e.code, e.place)) in
  let fields = "{ " ^ join ", " 400 (Printf.sprintf "f%d: Int") ^ " }" in
  ok "and says where loading stopped, in the types" (place ("type A = Int\ntype B = " ^ fields) = Some ("step-budget", Error.At (2, 1)));
  ok "and in the rules" (place ("type A = Int\n\n" ^ rule "s is \"b\"*0..400") = Some ("step-budget", Error.At (3, 1)))

(* ── warnings ── *)

let warnings () =
  let of_ text = match load text with Ok c -> (List.map (fun (w : Schema.warning) -> (w.wcode, w.wline, w.wcol)) c.warnings, c.warnings_left_out) | Error e -> ([ (e, 0, 0) ], 0) in
  ok "the first 200 warnings are kept, in source order, the others counted"
    (let kept, more = of_ (lines 1000 (fun i -> Printf.sprintf "@later type T%d = Int" i)) in
     List.length kept = 200 && more = 800 && List.nth kept 199 = ("unknown-attribute", 200, 1));
  let port = "type Port = closed < Port Int >\n  by \"x\"\n  where Port(n): 1 == 1\n  ok Port(1)\n  bad Port(0)\n" in
  ok "a spread of a type with a rule, also through an alias"
    (of_ (port ^ "type P = Port\ntype E = < ...Port >\ntype F = < ...P | X >") = ([ ("spread-drops-rule", 7, 15); ("spread-drops-rule", 8, 15) ], 0));
  ok "a warning says why a type is deprecated"
    (match load "@deprecated(\"use B\") type A = Int\ntype R = { a: A }" with
    | Ok { warnings = [ w ]; _ } -> w.wmessage = "A is deprecated: use B"
    | _ -> false);
  List.iter
    (fun (name, advice, want) -> ok ("the advice of @deprecated: " ^ name) (code (Printf.sprintf "@deprecated(\"%s\") type A = Int" advice) = want))
    [
      ("512 characters", String.concat "" (List.init 512 (fun _ -> "é")), "ok");
      ("513 characters", String.make 513 'a', "attribute-arguments");
      ("a line feed", "a\\nb", "attribute-arguments");
      ("a bidirectional control", "a\\u{202E}b", "attribute-arguments");
    ]

(* ── imports ── *)

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

let imports () =
  let dir = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "haus-ocaml-load-%d-%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday ()))) in
  Unix.mkdir dir 0o755;
  let file name = Filename.concat dir (name ^ ".schema.haus") in
  let compile name = Packages.compile (Packages.Entry { file = file name; root = None }) in
  for i = 0 to 199 do write (file (Printf.sprintf "f%d" i)) (Printf.sprintf "import ./f%d (T)\ntype U = T\ntype T = Int" (i + 1)) done;
  write (file "f200") "type T = Nope";
  let error = match compile "f1" with _ -> None | exception Error.Haus_error e -> Some e in
  ok "imports: a type both imported and defined, in a chain of files" (match error with Some e -> e.code = "duplicate-type" | None -> false);
  for i = 0 to 199 do write (file (Printf.sprintf "f%d" i)) (Printf.sprintf "import ./f%d (T%d)\ntype T%d = T%d" (i + 1) (i + 1) i (i + 1)) done;
  write (file "f200") "@later type T200 = Nope";
  (match compile "f0" with
  | _ -> ok "an error 200 files away" false
  | exception Error.Haus_error e ->
      ok "an error 200 files away is reported at the entry file's import, in a short message"
        (e.code = "unknown-type" && e.place = Error.At (1, 1) && String.starts_with ~prefix:"./f1 (1:1): ./f2 (1:1): " e.message && String.length e.message < 300));
  write (file "f200") "@later type T200 = Int";
  let c = compile "f0" in
  ok "a schema's warnings are the entry file's; those of others are found file by file"
    (c.warnings = [] && match List.rev c.app with { id; warnings = [ w ]; _ } :: _ -> id = "./f200" && w.wcode = "unknown-attribute" | _ -> false)

(* ── matching ── *)

let matching () =
  (* whether an `a` is the 31st character from the end is known only at the
     end: up to 32 paths are live, each with a capture of its own *)
  let schema = "chars c = \"a\" | \"b\"\n" ^ rule "s is c* {x: \"a\"} c*30 otherwise \"no\"" in
  match load schema with
  | Error c -> ok ("many live captures load: " ^ c) false
  | Ok c ->
      let d = Option.get (Schema.find c "T") in
      let text n = String.init n (fun i -> if i mod 3 = 0 then 'a' else 'b') in
      let accepts s = Result.is_ok (Decode.decode_value d (Value.variant "T" [ Value.string s ])) in
      ok "a pattern with 32 live paths" (accepts ("ba" ^ String.make 30 'b') && (not (accepts ("bb" ^ String.make 30 'b'))) && not (accepts "a"));
      let long = text 2_000_000 in
      ignore (accepts (text 1000));
      Gc.compact ();
      let before = (Gc.quick_stat ()).heap_words in
      ignore (accepts long);
      ok "nothing is kept for each character of the text" ((Gc.quick_stat ()).heap_words - before < 2_000_000)

let lengths () =
  (* longer than the default text limit: integers past 64 bits are exact *)
  let long = Value.Unsafe.string (String.make 17_000_000 'x') in
  let holds condition =
    match load (rule condition) with
    | Error _ -> false
    | Ok c -> Result.is_ok (Decode.decode_value (Option.get (Schema.find c "T")) (Value.Unsafe.variant "T" [ long ]))
  in
  ok "len times a literal past 2^63" (holds "len(s) * 549755813887 > 0");
  ok "its remainder and quotient" (holds "len(s) * 549755813887 mod 10 == 0 and len(s) * 549755813887 div 549755813887 == 17000000");
  ok "a negative one, rounded down" (holds "(0 - len(s) * 549755813887) div 549755813887 == -17000000 and -(len(s) * 549755813887) < -9223372036854775807");
  ok "and in a range and a set" (holds "not (len(s) * 549755813887 in 0..9223372036854775807) and not (len(s) * 549755813887 in {1, 2})")

let () =
  instances ();
  linear ();
  stack ();
  budget ();
  meter ();
  warnings ();
  imports ();
  matching ();
  lengths ();
  Printf.printf "load: %d passed, %d failed\n" !passed !failures;
  if !failures > 0 then exit 1
