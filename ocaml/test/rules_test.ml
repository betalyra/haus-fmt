(* Tests of the rule language (spec/rules.md): the rules conformance suite
   (test-suite/rules/cases/*.batch) run in process through the batch format
   of Appendix A, nesting at its limit (§7.6), rules on every
   decode path of the binding (§9.5), the official schemas' examples (§10),
   and the error codes against spec/errors.haus. *)

open Haus

let failures = ref 0
let passed = ref 0

let ok name cond =
  if cond then incr passed
  else begin
    incr failures;
    Printf.printf "FAIL %s\n%!" name
  end

let repo =
  let rec up d n =
    if Sys.file_exists (Filename.concat d "test-suite/rules/README.md") then d
    else if n = 0 then failwith "test-suite not found"
    else up (Filename.dirname d) (n - 1)
  in
  match Sys.getenv_opt "HAUS_REPO" with Some d -> d | None -> up (Sys.getcwd ()) 8

let read path = In_channel.with_open_bin path In_channel.input_all

(* ── the conformance suite (test-suite/rules/README.md, "The .batch format") ── *)

type section = { title : string; kind : string; rules : string list; cases : string list; expected : string list }

let sections text =
  let lines = String.split_on_char '\n' text |> List.map (fun l -> if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l) in
  let finish s = { s with rules = List.rev s.rules; cases = List.rev s.cases; expected = List.rev s.expected } in
  let rec go acc cur part = function
    | [] -> List.rev (match cur with Some s -> finish s :: acc | None -> acc)
    | l :: rest when String.starts_with ~prefix:"=== " l -> (
        let words = String.split_on_char ' ' (String.sub l 4 (String.length l - 4)) in
        match words with
        | ("rules" | "rules-file" | "rules-hex") as kind :: title ->
            let acc = match cur with Some s -> finish s :: acc | None -> acc in
            go acc (Some { title = String.concat " " title; kind; rules = []; cases = []; expected = [] }) `Rules rest
        | "cases" :: _ -> go acc cur `Cases rest
        | _ -> go acc cur `Expected rest)
    | l :: rest -> (
        match cur with
        | None -> go acc cur part rest
        | Some s ->
            let s = match part with `Rules -> { s with rules = l :: s.rules } | `Cases -> { s with cases = l :: s.cases } | `Expected -> { s with expected = l :: s.expected } in
            go acc (Some s) part rest)
  in
  go [] None `Rules lines

let body lines =
  let rec drop = function l :: r when String.trim l = "" -> drop r | l -> l in
  List.rev (drop (List.rev lines)) |> List.map (fun l -> l ^ "\n") |> String.concat ""

let rules_bytes s =
  match s.kind with
  | "rules" -> body s.rules
  | "rules-file" -> read (Filename.concat repo ("test-suite/rules/" ^ String.trim s.title))
  | _ ->
      let h = String.concat "" s.rules |> String.to_seq |> Seq.filter (fun c -> c <> ' ' && c <> '\t') |> String.of_seq in
      Option.get (Rule_batch.of_hex h)

let suite () =
  let dir = Filename.concat repo "test-suite/rules/cases" in
  let files = Sys.readdir dir |> Array.to_list |> List.filter (String.ends_with ~suffix:".batch") |> List.sort compare in
  List.iter
    (fun f ->
      List.iteri
        (fun k s ->
          let got = Rule_batch.run k (rules_bytes s) (body s.cases) in
          let want = List.filter (fun l -> String.trim l <> "") s.expected in
          ok (Printf.sprintf "%s [%d] %s" f k s.title) (got = want))
        (sections (read (Filename.concat dir f))))
    files

(* ── nesting (§7.6) ── *)

let rule_with cond = Printf.sprintf "type T = closed < T String >\n  by \"t\"\n  where T(s): %s\n  ok T(\"a\")\n  bad T(\"b\")\n" cond

let load_code text =
  match Schema.check_text text with _ -> "ok" | exception Error.Haus_error e -> e.code

let nesting () =
  let parens n inner = String.make n '(' ^ inner ^ String.make n ')' in
  ok "128 levels load" (load_code (rule_with ("len(s) > " ^ parens 128 "-5")) = "ok");
  ok "129 levels: rule-too-large" (load_code (rule_with ("len(s) > " ^ parens 129 "-5")) = "rule-too-large");
  (* far beyond the limit: no stack overflow *)
  List.iter
    (fun n ->
      ok (Printf.sprintf "%d parentheses in an expression" n) (load_code (rule_with ("len(s) > " ^ parens n "1")) = "rule-too-large");
      ok (Printf.sprintf "%d parentheses in a pattern" n) (load_code (rule_with ("s is " ^ parens n "\"a\"")) = "rule-too-large");
      ok (Printf.sprintf "%d unary minus" n) (load_code (rule_with ("len(s) > " ^ String.concat "" (List.init n (fun _ -> "-(")) ^ "1" ^ String.make n ')')) = "rule-too-large");
      ok (Printf.sprintf "%d nots" n) (load_code (rule_with (String.concat "" (List.init n (fun _ -> "not ")) ^ "len(s) > 0")) = "rule-too-large"))
    [ 129; 2000; 100_000 ];
  (* operator chains of any length, without recursing per operator *)
  let chain n = "len(s)" ^ String.concat "" (List.init n (fun _ -> " + -1")) ^ " > 0" in
  ok "a chain of 96 operations loads" (load_code (rule_with (chain 94)) = "ok");
  ok "a chain of 97 operations: rule-too-large" (load_code (rule_with (chain 95)) = "rule-too-large");
  ok "a chain of 200,000 terms: rule-too-large" (load_code (rule_with (chain 200_000)) = "rule-too-large");
  let schema = Schema.check_text (rule_with (chain 94)) in
  let d = Option.get (Schema.find schema "T") in
  let long = String.make 95 'x' and short = String.make 94 'x' in
  let decode s = Decode.decode_value d (Value.variant "T" [ Value.string s ]) in
  ok "a chain of 96 operations evaluates: holds" (Result.is_ok (decode long));
  ok "a chain of 96 operations evaluates: fails" (match decode short with Error e -> e.code = "rule-rejected" | Ok _ -> false)

(* ── decode paths (§9.1, §9.5) ── *)

let schema_text =
  {|type Pos = closed < Pos Int32 >
  by "test"
  where Pos(n): n > 0 otherwise "not positive"
  ok  Pos(1)
  bad Pos(0)

type Code = closed < Code String >
  by "test"
  where Code(s): s is upper*3 otherwise "not a code"
  ok  Code("EUR")
  bad Code("eur")

type Box = closed { at: Pos, code: Code, hidden: Maybe (Secret Pos) }
type Items = Stream Pos
|}

let decode_paths () =
  let sc = Schema.check_text schema_text in
  let def n = Option.get (Schema.find sc n) in
  let first_error d text =
    let issues = Decode.read_text ~first:true ~hints:false d text (fun _ _ -> ()) in
    List.find_map (function Decode.Err e -> Some (e.code, e.path, e.message, e.detail) | _ -> None) issues
  in
  ok "text: accepted" (first_error (def "Box") {|{ at: Pos(2), code: Code("EUR"), hidden: None }|} = None);
  ok "text: rule-rejected at the part's place, with the type id"
    (first_error (def "Box") {|{ at: Pos(0), code: Code("EUR"), hidden: None }|}
    = Some ("rule-rejected", "$.at", "not positive", Some "./schema#Pos"));
  ok "text: length first and the match"
    (first_error (def "Box") {|{ at: Pos(1), code: Code("EURO"), hidden: None }|}
    = Some ("rule-rejected", "$.code", "longer than 3 characters", Some "./schema#Code"));
  ok "a Secret: invalid-secret at the secret, nothing of the value"
    (match first_error (def "Box") {|{ at: Pos(1), code: Code("EUR"), hidden: Some(Pos(-4)) }|} with
    | Some ("invalid-secret", "$.hidden[0]", m, None) -> not (String.contains m '4')
    | _ -> false);
  ok "a stream: each item, at its index"
    (first_error (def "Items") "Pos(1), Pos(2), Pos(0), Pos(3)" = Some ("rule-rejected", "$[2]", "not positive", Some "./schema#Pos"));
  let all = Decode.read_text ~first:false ~hints:false (def "Items") "Pos(0), Pos(1), Pos(-1)" (fun _ _ -> ()) in
  ok "check-only, every error: the same errors"
    (List.filter_map (function Decode.Err e -> Some (e.code, e.path) | _ -> None) all = [ ("rule-rejected", "$[0]"); ("rule-rejected", "$[2]") ]);
  ok "decode_value: the same error"
    (match Decode.decode_value (def "Pos") (Value.variant "Pos" [ Value.number "-1" ]) with
    | Error e -> e.code = "rule-rejected" && e.path = "$"
    | Ok _ -> false);
  (* the rule is checked on the value the shape decoded, before the type's codec (§9.1) *)
  let seen = ref [] in
  let codec = { Decode.cdecode = (fun x -> seen := x :: !seen; Ok (Decode.Hosted ("./schema#Pos", x))); cencode = Fun.id } in
  let cfg = Decode.config (fun id -> if id = "./schema#Pos" then Some codec else None) in
  ok "a codec runs after the rule: a rejected value never reaches it"
    (match Decode.decode_value ~cfg (def "Pos") (Value.variant "Pos" [ Value.number "0" ]) with
    | Error e -> e.code = "rule-rejected" && !seen = []
    | Ok _ -> false);
  ok "a codec runs after the rule: an accepted value does"
    (Result.is_ok (Decode.decode_value ~cfg (def "Box") (Parser.parse {|{ at: Pos(3), code: Code("ABC"), hidden: None }|})) && List.length !seen = 1);
  ok "encoding: the codecs of the config see the value, and may refuse it"
    (let no = { codec with cdecode = (fun _ -> Error "no") } in
     let cfg = Decode.config (fun id -> if id = "./schema#Pos" then Some no else None) in
     match Decode.encode ~cfg (def "Pos") (Decode.Case ("Pos", [ Decode.Int "3" ], false)) with
     | _ -> false
     | exception Decode.Failed e -> e.code = "cannot-encode" && e.path = "$");
  (* a package's rules, through the package layer (packages.md §6) *)
  let pkg =
    Packages.make ~manifest:{|{ name: "@acme/codes", version: "1.2.0" }|}
      ~schema:"type Sku = closed < Sku String >\n  by \"acme\"\n  where Sku(s): s is \"S-\" digit*4 otherwise \"not a SKU\"\n  ok Sku(\"S-0001\")\n  bad Sku(\"S-1\")\n" ()
  in
  let c =
    Packages.compile ~given:{ Packages.no_packages with direct = [ pkg ] }
      (Packages.Text "import @acme/codes (Sku)\ntype Order = closed { sku: Sku }\n")
  in
  let order = Option.get (Packages.find c "Order") in
  ok "a package's rule: rule-rejected with the package's type id"
    (match Decode.decode_value ~cfg:c.config order (Parser.parse {|{ sku: Sku("X-1") }|}) with
    | Error e -> e.code = "rule-rejected" && e.path = "$.sku" && e.detail = Some "@acme/codes@1#Sku" && e.message = "not a SKU"
    | Ok _ -> false);
  ok "a package's rule: accepted" (Result.is_ok (Decode.decode_value ~cfg:c.config order (Parser.parse {|{ sku: Sku("S-1234") }|})));
  (* integers beyond OCaml's 63 bits, evaluated exactly in 64 *)
  let wide = Schema.check_text "type G = closed < G Int64 >\n  by \"t\"\n  where G(g): g div 2 >= 4611686018427387903 otherwise \"small\"\n  ok G(9223372036854775807)\n  bad G(0)\n" in
  let g = Option.get (Schema.find wide "G") in
  let decode_g n = Decode.decode_value g (Value.variant "G" [ Value.number n ]) in
  ok "64-bit: 2^63 - 1 div 2 holds" (Result.is_ok (decode_g "9223372036854775807"));
  ok "64-bit: 2^63 - 3 div 2 fails" (match decode_g "9223372036854775805" with Error e -> e.message = "small" | Ok _ -> false);
  ok "a reversed count of huge numbers is rule-invalid (§5.1, before the size)"
    (load_code (rule_with "s is \"a\"*99999999999999999999..99999999999999999998") = "rule-invalid");
  ok "a count of huge numbers is schema-too-large"
    (load_code (rule_with "s is \"a\"*99999999999999999998..99999999999999999999") = "schema-too-large");
  (* load errors from a schema binding *)
  ok "a rule error from Schema.check_text" (load_code "type T = closed < T String >\n by \"t\"\n where T(s): s is \"a\"* \"a\"*\n ok T(\"a\")\n bad T(\"b\")\n" = "rule-invalid");
  ok "a rule-language word as a type parameter" (load_code "type T in = String\n" = "schema-syntax");
  ok "core §14 in a schema binding: duplicate-type"
    (load_code "type T = closed < T String >\n by \"t\"\n where T(s): len(s) > 0\n ok T(\"a\")\n bad T(\"\")\ntype T = String\n" = "duplicate-type")

(* ── integers of any size (§6.5): a text longer than the default limit, under a raised one ── *)

let big_integers () =
  let module B = Rule_eval.Big in
  (* q·k + r = a with 0 <= r < k, for numbers of many limbs and both signs *)
  let rng = Random.State.make [| 7 |] in
  let some () = Int64.shift_right (Random.State.bits64 rng) (Random.State.int rng 64) in
  let holds = ref true in
  for _ = 1 to 20_000 do
    let a = List.fold_left (fun a n -> B.add (B.mul a (B.of_int64 n)) (B.of_int64 (some ()))) (B.of_int64 (some ())) (List.init (Random.State.int rng 6) (fun _ -> some ())) in
    let k = Int64.add (Int64.shift_right_logical (Random.State.bits64 rng) (1 + Random.State.int rng 62)) 1L in
    let q, r = B.div_mod a k in
    let again = B.add (B.mul q (B.of_int64 k)) (B.of_int64 r) in
    if not (B.compare again a = 0 && Int64.compare r 0L >= 0 && Int64.compare r k < 0 && B.compare (B.sub a again) (B.of_int64 0L) = 0) then holds := false
  done;
  ok "Big: q·k + r is the number again" !holds;
  let small = [ Int64.min_int; Int64.max_int; -1L; 0L; 1L; 1073741823L; 1073741824L; -1073741824L; 4611686018427387904L ] in
  ok "Big: 64 bits go in and out, in order"
    (List.for_all (fun a -> B.fits (B.of_int64 a) && B.to_int64 (B.of_int64 a) = a && List.for_all (fun b -> compare (B.compare (B.of_int64 a) (B.of_int64 b)) 0 = compare (Int64.compare a b) 0) small) small);
  ok "Big: 2^63 doesn't fit" (not (B.fits (B.neg (B.of_int64 Int64.min_int))));
  let limits = Limits.make ~max_text_length:17_000_000 () in
  let long = Value.variant ~limits "T" [ Value.string ~limits (String.make 16_777_217 'a') ] in
  let decode condition =
    let text = "type T = closed < T String >\n  by \"t\"\n  where T(s): " ^ condition ^ "\n  ok T(\"a\")\n  bad T(\"b\")\n" in
    match Decode.decode_value ~limits (Option.get (Schema.find (Schema.check_text text) "T")) long with Ok _ -> "ok" | Error e -> e.code
  in
  let max = " * 9223372036854775807)" in
  let product = "(((((len(s) div 16777217)" ^ max ^ max ^ max ^ max in
  List.iter
    (fun (condition, want) -> ok ("a text of 16,777,217 characters: " ^ condition) (decode condition = want))
    [
      (product ^ " > 0", "ok");
      ("-" ^ product ^ " < -9223372036854775807", "ok");
      (product ^ " mod 9223372036854775807 == 0", "ok");
      ("(" ^ product ^ " + 5) mod 9223372036854775807 == 5", "ok");
      (product ^ " div 9223372036854775807 > 9223372036854775807", "ok");
      (product ^ " in { 1, 0 }", "rule-rejected");
      ("(len(s) * 536870911) mod 2 == 1", "ok");
      ("(if len(s) > 16777216 then " ^ product ^ " else 0) > 9223372036854775807", "ok");
      ("not (len(s) > 5 and " ^ product ^ " in 0..9223372036854775807)", "ok");
    ]

(* ── the standard modules and the package layer 0.3 ── *)

let has s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let compile_error text =
  match Packages.compile (Packages.Text text) with _ -> None | exception Error.Haus_error e -> Some e

let standard () =
  (* std/time through the rule engine: invalid-time at the string, the rule's message *)
  let sc = Schema.check_text "import std/time (Date, TimeZone)\ntype D = Date\ntype Z = TimeZone\n" in
  let decode name text = Decode.decode_value (Option.get (Schema.find sc name)) (Parser.parse text) in
  ok "std/time: a valid Date" (Result.is_ok (decode "D" {|Date("2024-02-29")|}));
  ok "std/time: invalid-time at the string, with the rule's message"
    (match decode "D" {|Date("2026-02-29")|} with
    | Error e -> e.code = "invalid-time" && e.path = "$[0]" && e.message = "not a Date: the month has no such day"
    | Ok _ -> false);
  ok "std/time: another tag is type-mismatch at the value"
    (match decode "D" {|Instant("2026-02-28")|} with Error e -> e.code = "type-mismatch" && e.path = "$" | Ok _ -> false);
  ok "std/time: Z is no zone name"
    (match decode "Z" {|TimeZone("Z")|} with Error e -> e.code = "invalid-time" && e.message = "not a TimeZone: Z is the offset letter, not a zone name" | Ok _ -> false);
  (* std/uuid: an ordinary module with its rule *)
  let su = Schema.check_text "import std/uuid (Uuid)\ntype Id = { id: Uuid }\n" in
  let id = Option.get (Schema.find su "Id") in
  ok "std/uuid: the nil UUID" (Result.is_ok (Decode.decode_value id (Parser.parse {|{ id: Uuid("00000000-0000-0000-0000-000000000000") }|})));
  ok "std/uuid: uppercase is rule-rejected, with the type id std/uuid#Uuid"
    (match Decode.decode_value id (Parser.parse {|{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }|}) with
    | Error e -> e.code = "rule-rejected" && e.path = "$.id" && e.detail = Some "std/uuid#Uuid"
    | Ok _ -> false);
  ok "std/uuid: no other type" (load_code "import std/uuid (Guid)\ntype T = Guid\n" = "unknown-import");
  ok "std/uuid: can't be spread directly" (load_code "import std/uuid (Uuid)\ntype V = < ...Uuid | Other >\n" = "invalid-spread");
  ok "std/uuid: can't be spread through an alias" (load_code "import std/uuid (Uuid)\ntype U = Uuid\ntype V = < ...U | Other >\n" = "invalid-spread");
  ok "std/nothing is unknown-module" (load_code "import std/nothing (X)\ntype T = X\n" = "unknown-module");
  (* core §13.2: the former package @haus-fmt/uuid points to std/uuid *)
  ok "import @haus-fmt/uuid: import-not-found, saying to import std/uuid"
    (match compile_error "import @haus-fmt/uuid@1 (Uuid)\ntype T = Uuid\n" with
    | Some e -> e.code = "import-not-found" && has e.message "import std/uuid"
    | None -> false);
  (* packages.md §4: the manifest's field rules is package-manifest where the package is reached *)
  let codes = Packages.make ~manifest:{|{ name: "@acme/codes", version: "1.0.0", rules: {} }|} ~schema:"type Code = < >\n" () in
  let with_codes text = Packages.compile ~given:{ Packages.no_packages with direct = [ codes ] } (Packages.Text text) in
  ok "the rules field, not reached: no error" (match with_codes "type T = Int\n" with _ -> true | exception Error.Haus_error _ -> false);
  ok "the rules field, reached: package-manifest"
    (match with_codes "import @acme/codes (Code)\ntype T = Code\n" with
    | _ -> false
    | exception Error.Haus_error e -> e.code = "package-manifest" && has e.message "@acme/codes" && has e.message "rules")

(* ── a function's parameters take the kinds of its first call (§6.4) ── *)

let kinds () =
  let same = "fn same(a, b) = a == b\n" in
  ok "integers, then texts: rule-invalid" (load_code (same ^ rule_with "same(len(s), 3) and same(s, \"abc\")") = "rule-invalid");
  ok "an unused parameter's kind is fixed too" (load_code ("fn k(x) = 1 > 0\n" ^ rule_with "k(len(s)) and k(s)") = "rule-invalid");
  ok "the same kinds at every call load" (load_code (same ^ rule_with "same(len(s), 3) or same(len(s), 4)") = "ok");
  (* clean-rooms.batch [36]: reordered arguments of three kinds; each body is checked once *)
  let params = List.init 9 (fun i -> Printf.sprintf "a%d" (i + 1)) in
  let join = String.concat ", " in
  let swapped = join ("a2" :: "a1" :: List.filteri (fun i _ -> i >= 2) params) in
  let rotated = join (List.tl params @ [ "a1" ]) in
  let fns =
    Printf.sprintf "fn f1(%s) = 1 > 0\n" (join params)
    ^ String.concat ""
        (List.init 39 (fun i -> Printf.sprintf "fn f%d(%s) = f%d(%s) and f%d(%s)\n" (i + 2) (join params) (i + 1) swapped (i + 1) rotated))
  in
  let text =
    fns
    ^ "type T = closed < T String Float64 >\n  by \"t\"\n  where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)\n  ok T(\"a\", 1.0)\n  bad T(\"\", 1.0)\n"
  in
  let start = Sys.time () in
  ok "the chain of 40 functions reordering three kinds: rule-invalid" (load_code text = "rule-invalid");
  ok "... at once, not in exponential time" (Sys.time () -. start < 5.)

(* ── the official schemas' examples (§10) ── *)

let examples () =
  List.iter
    (fun name ->
      let text = read (Filename.concat repo ("test-suite/rules/schemas/" ^ name)) in
      let sc = Schema.check_text text in
      let file = Schema_parser.parse text in
      List.iter
        (fun (d : Schema_ast.def) ->
          match d.rule with
          | None -> ()
          | Some r ->
              let def = Option.get (Schema.find sc d.name) in
              List.iter
                (fun (x : Rule_ast.example) ->
                  let holds =
                    match Decode.decode_value def x.value with
                    | Ok _ -> x.ok
                    | Error e -> (not x.ok) && e.code = "rule-rejected" && e.path = "$" && e.detail = Some def.id
                  in
                  ok (Printf.sprintf "%s %s example %s" name d.name (Canonical.canonical x.value)) holds)
                r.examples)
        file.defs)
    [ "std-time.schema.haus"; "std-uuid.schema.haus"; "money.schema.haus"; "geo.schema.haus"; "net.schema.haus" ]

(* ── error codes ── *)

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let codes () =
  let catalogue = read (Filename.concat repo "spec/errors.haus") in
  List.iter
    (fun code -> ok ("code in spec/errors.haus: " ^ code) (contains catalogue (Printf.sprintf "code: %S" code)))
    [ "schema-syntax"; "rule-invalid"; "rule-too-large"; "rule-rejected"; "rule-example"; "invalid-secret"; "cannot-encode" ]

(* ── what costs too much ── *)

let messages () =
  let says code message text =
    match Schema.check_text text with
    | _ -> ok ("doesn't load: " ^ message) false
    | exception Error.Haus_error e ->
        if e.message <> message then print_endline e.message;
        ok message (e.code = code && e.message = message)
  in
  let rule = says "rule-too-large" and costs total name dearest =
    says "schema-too-large"
      (Printf.sprintf "the schema costs too much to load: %s with %s, at most 16,777,216 (spec §14)%s" total name
         (if dearest = "" then "" else ". The dearest so far: " ^ dearest))
  in
  let lines a b f = String.concat "" (List.init (b - a + 1) (fun i -> f (a + i))) in
  let tagged = Printf.sprintf "type T = < >\n  by \"t\"\n  where tag is %s\n  ok T\n  bad U" in
  let wide = "chars c = \"a\" | \"b\"\n" in
  rule "the clause of T takes 97 operations for one value, at most 96 (rules.md §7.4)" (rule_with ("len(s)" ^ lines 1 95 (fun _ -> " + 1") ^ " > 0"));
  rule "the clause of T takes more than 96 operations for one value (rules.md §7.4)" (rule_with ("s is \"a\"" ^ lines 1 96 (fun _ -> ", s is \"a\"")));
  rule "the tag clause of T takes more than 32 operations for one value (rules.md §7.4)" (tagged (lines 1 32 (Printf.sprintf " {c%d: \"A\"}")));
  rule "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)" (tagged "upper* \"A\" upper*31");
  rule "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)" (wide ^ rule_with "s is c* \"a\" c*31");
  rule "the clause of Of and those of the types inside take 88 steps for each character of an argument, at most 64 (rules.md §7.5)"
    (wide
    ^ "type In = closed < In String >\n  by \"t\"\n  where In(s): s is c* \"a\" c*20\n  ok In(\"\")\n  bad In(\"\")\n"
    ^ "type T = closed < Of In >\n  by \"t\"\n  where Of(In(s)): s is c* \"a\" c*20\n  ok Of(In(\"\"))\n  bad Of(In(\"\"))\n");
  costs "17,303,360" "T" "big (2,162,880)"
    ("pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n" ^ rule_with ("s is big" ^ lines 1 6 (fun _ -> ", s is big")));
  costs "16,793,504" "R1021" "R1020 (32,736), R1019 (32,704), R1018 (32,672)"
    ("type R0 = { f0: Int }\n" ^ lines 1 1021 (fun i -> Printf.sprintf "type R%d = { ...R%d, f%d: Int }\n" i (i - 1) i));
  costs "16,779,456" "G" "B (64,032), U0 (64), U1 (64)"
    ("type B = { " ^ lines 0 999 (Printf.sprintf "b%d: Int, ") ^ "}\ntype G a = { ...B, x: a }\n"
    ^ lines 0 599 (fun i -> Printf.sprintf "type A%d = {}\ntype U%d = G A%d\n" i i i));
  costs "18,923,584" "T" "" (rule_with "s is (\"a\"*255)*12")

let () =
  suite ();
  nesting ();
  messages ();
  decode_paths ();
  kinds ();
  big_integers ();
  standard ();
  examples ();
  codes ();
  Printf.printf "rules: %d passed, %d failed\n" !passed !failures;
  if !failures > 0 then exit 1
