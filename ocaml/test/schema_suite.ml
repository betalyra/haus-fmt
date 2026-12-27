(* The schema suites (test-suite/README.md): schema/ (cases and invalid),
   check/, stream/typed, and the prelude and std/time files. *)

open Haus

let read_file path = In_channel.with_open_bin path In_channel.input_all

let files dir ext =
  Sys.readdir dir |> Array.to_list |> List.filter (fun f -> Filename.check_suffix f ext) |> List.sort compare

let field v k = match v with Value.Record (fs, _) -> List.assoc_opt k fs | _ -> None
let str v k = match field v k with Some (Value.String s) -> s | _ -> failwith ("no string " ^ k)
let str_opt v k = match field v k with Some (Value.String s) -> Some s | _ -> None
let is_true v k = match field v k with Some (Value.Variant ("True", [], _)) -> true | _ -> false
let strings v k = match field v k with Some (Value.Array (l, _)) -> List.map (function Value.String s -> s | _ -> "") l | _ -> []

let short v = let s = Canonical.canonical v in if String.length s > 80 then String.sub s 0 80 else s

let show_err (e : Decode.error) = Printf.sprintf "%s at %s: %s" e.code e.path e.message

let err_str = function
  | Error.Haus_error e -> Error.to_string e
  | Decode.Failed e -> show_err e
  | e -> Printexc.to_string e

(* One Ok or Err case of the schema suite, decoded with [def]. *)
let run_case ~check dir name (c : Value.t) (find : string -> Types.def option) =
  match c with
  | Value.Variant (kind, [ c ], _) -> (
      let ty = str c "type" in
      let input = Option.get (field c "input") in
      match find ty with
      | None -> check dir name false (fun () -> "no type " ^ ty)
      | Some d -> (
          let got = Decode.decode_value d input in
          match (kind, got) with
          | "Ok", Ok x -> (
              let want = match field c "output" with Some o -> o | None -> input in
              match Decode.encode ~reveal_secrets:true d x with
              | exception e -> check dir name false (fun () -> "encode: " ^ err_str e)
              | v ->
                  let again = try Ok (Decode.encode d x) with Decode.Failed e -> Error e in
                  let secrets = strings c "secrets" in
                  let ok_secret =
                    match (secrets, again) with
                    | [], Ok v2 -> Canonical.equals v2 want
                    | _ :: _, Error e -> e.code = "cannot-encode" && List.mem e.path secrets
                    | _ -> false
                  in
                  check dir name (Canonical.equals v want && ok_secret) (fun () ->
                      Printf.sprintf "wrote %s, want %s%s" (Canonical.canonical v) (Canonical.canonical want)
                        (match again with Ok _ -> " (no secret refused)" | Error e -> " (" ^ show_err e ^ ")")))
          | "Err", Error e ->
              let code = str c "code" and path = str c "path" in
              check dir name (e.code = code && e.path = path) (fun () -> Printf.sprintf "want %s at %s, got %s" code path (show_err e))
          | "Ok", Error e -> check dir name false (fun () -> "rejected: " ^ show_err e)
          | _, Ok x -> check dir name false (fun () -> "accepted: " ^ Canonical.canonical (Decode.encode ~reveal_secrets:true d x))
          | _ -> check dir name false (fun () -> "bad case")))
  | _ -> check dir name false (fun () -> "bad case")

(* The same schema with every attribute removed (attributes don't matter, §15). *)
let rec strip_ty (t : Schema_ast.ty) : Schema_ast.ty =
  match t with
  | Name (n, p, args) -> Name (n, p, List.map strip_ty args)
  | Param _ -> t
  | Record r ->
      Record { r with members = List.map (function Schema_ast.Field f -> Schema_ast.Field { f with fattrs = []; fty = strip_ty f.fty } | m -> m) r.members }
  | Variant v ->
      Variant { v with alts = List.map (function Schema_ast.Case c -> Schema_ast.Case { c with cattrs = []; args = List.map strip_ty c.args } | a -> a) v.alts }

let without_attributes text =
  let f = Schema_parser.parse text in
  Schema.check { f with defs = List.map (fun (d : Schema_ast.def) -> { d with dattrs = []; body = strip_ty d.body }) f.defs }

let schema_cases ~root ~check =
  let dir = Filename.concat root "schema" in
  List.iter
    (fun f ->
      let base = Filename.chop_suffix f ".schema.haus" in
      let text = read_file (Filename.concat dir f) in
      List.iter
        (fun (suite, load) ->
          match load text with
          | exception e -> check suite base false (fun () -> err_str e)
          | (sc : Schema.checked) ->
              let cases = Parser.parse_all (read_file (Filename.concat dir (base ^ ".cases.haus"))) in
              List.iteri (fun i c -> run_case ~check suite (Printf.sprintf "%s#%d %s" base i (short c)) c (Schema.find sc)) cases)
        [ ("schema", fun t -> Schema.check_text t); ("schema-no-attributes", without_attributes) ])
    (files dir ".schema.haus")

let schema_invalid ~root ~check =
  let dir = Filename.concat root "schema/invalid" in
  List.iter
    (fun f ->
      let base = Filename.chop_suffix f ".schema.haus" in
      let want = String.trim (read_file (Filename.concat dir (base ^ ".error"))) in
      match Schema.check_text (read_file (Filename.concat dir f)) with
      | exception Error.Haus_error e -> check "schema-invalid" base (e.code = want) (fun () -> "want " ^ want ^ ", got " ^ Error.to_string e)
      | exception e -> check "schema-invalid" base false (fun () -> err_str e)
      | _ -> check "schema-invalid" base false (fun () -> "accepted; want " ^ want))
    (files dir ".schema.haus")

(* The prelude parses; the standard modules load and are the built-in ones. *)
let spec_files ~root ~check =
  let spec = Filename.concat (Filename.dirname root) "spec" in
  (match Schema_parser.parse (read_file (Filename.concat spec "prelude.schema.haus")) with
  | exception e -> check "spec-schemas" "prelude" false (fun () -> err_str e)
  | f ->
      let names = List.map (fun (d : Schema_ast.def) -> d.name) f.defs in
      check "spec-schemas" "prelude" (names = [ "Bool"; "Maybe"; "Result" ]) (fun () -> String.concat "," names));
  let time = Ptbl.fold (fun k _ acc -> k :: acc) Schema.std_time [] in
  List.iter
    (fun (name, built_in) ->
      match Schema.check_text ~prefix:("std/" ^ name) (read_file (Filename.concat spec ("std/" ^ name ^ ".schema.haus"))) with
      | exception e -> check "spec-schemas" ("std/" ^ name) false (fun () -> err_str e)
      | sc ->
          let names = List.sort compare (List.map fst sc.defs) in
          check "spec-schemas" ("std/" ^ name) (names = List.sort compare built_in) (fun () -> String.concat "," names))
    [ ("time", time); ("uuid", List.map fst Schema.std_uuid_defs) ]

(* ── stream/typed ── *)

let stream_typed ~root ~check =
  let sc = Schema.check_text (read_file (Filename.concat root "stream/typed.schema.haus")) in
  let cases = Parser.parse_all (read_file (Filename.concat root "stream/typed.cases.haus")) in
  List.iteri
    (fun i c ->
      match c with
      | Value.Variant (kind, [ c ], _) -> (
          let name = Printf.sprintf "#%d %s" i (short c) in
          let d = Option.get (Schema.find sc (str c "type")) in
          let out = ref [] in
          let text = match field c "text" with Some (Value.Bytes b) -> b | _ -> str c "text" in
          let issues = Decode.read_text ~cut:false ~first:true ~hints:false d text (fun _ x -> out := Decode.encode d x :: !out) in
          let errs = List.filter (function Decode.Hint _ -> false | _ -> true) issues in
          match (kind, errs) with
          | "Ok", [] ->
              let got = if d.is_stream then Value.Unsafe.array (List.rev !out) else (match !out with [ v ] -> v | _ -> Value.Unsafe.array []) in
              check "stream-typed" name (Canonical.equals got (Option.get (field c "output"))) (fun () -> Canonical.canonical got)
          | "Err", [ Decode.Err e ] ->
              check "stream-typed" name (e.code = str c "code" && e.path = str c "path") (fun () -> show_err e)
          | _, l ->
              check "stream-typed" name false (fun () ->
                  String.concat "; " (List.map (function Decode.Err e -> show_err e | Decode.Syntax e -> Error.to_string e | Decode.Hint (c, p) -> c ^ " " ^ p | Decode.Stopped m -> m) l)))
      | _ -> ())
    cases

(* ── check/ ── *)

type entry = W of string * int * int | E of string * string | H of string * string | S of string * int * int

let entry_str = function
  | W (c, l, col) -> Printf.sprintf "Warning(%s,%d,%d)" c l col
  | E (c, p) -> Printf.sprintf "Error(%s,%s)" c p
  | H (c, p) -> Printf.sprintf "Hint(%s,%s)" c p
  | S (c, l, col) -> Printf.sprintf "Syntax(%s,%d,%d)" c l col

let entry_of (v : Value.t) =
  let n = function Value.Number n -> int_of_string n | _ -> 0 in
  let s = function Value.String s -> s | _ -> "" in
  match v with
  | Value.Variant ("Warning", [ c; l; col ], _) -> W (s c, n l, n col)
  | Value.Variant ("Error", [ c; p ], _) -> E (s c, s p)
  | Value.Variant ("Hint", [ c; p ], _) -> H (s c, s p)
  | Value.Variant ("Syntax", [ c; l; col ], _) -> S (s c, n l, n col)
  | _ -> W ("?", 0, 0)

(* invalid-utf8's place is informative: compared by code only *)
let same a b =
  match (a, b) with
  | S ("invalid-utf8", _, _), S ("invalid-utf8", _, _) -> true
  | _ -> a = b

let multiset_equal want got =
  let rec go want got =
    match want with
    | [] -> got = []
    | w :: rest -> (
        match List.find_index (same w) got with
        | Some i -> go rest (List.filteri (fun j _ -> j <> i) got)
        | None -> false)
  in
  go want got

let check_suite ~root ~check =
  let cases = Parser.parse_all (read_file (Filename.concat root "check/cases.haus")) in
  List.iteri
    (fun i c ->
      match c with
      | Value.Variant (kind, [ c ], _) ->
          let name = Printf.sprintf "#%d %s" i (short c) in
          let got =
            try
              let sc = Schema.check_text (str c "schema") in
              match kind with
              | "Schema" -> Ok (List.map (fun (w : Schema.warning) -> W (w.wcode, w.wline, w.wcol)) sc.warnings)
              | _ ->
                  let d = Option.get (Schema.find sc (str c "type")) in
                  (* a string, or a byte string for a text that isn't UTF-8 *)
                  let data = match field c "data" with Some (Value.Bytes b) -> b | _ -> str c "data" in
                  let issues = Decode.read_text ~first:(is_true c "first") ~hints:true d data (fun _ _ -> ()) in
                  Ok
                    (List.filter_map
                       (function
                         | Decode.Err e -> Some (E (e.code, e.path))
                         | Decode.Hint (c, p) -> Some (H (c, p))
                         | Decode.Stopped _ -> None
                         | Decode.Syntax e -> (
                             match e.place with Error.At (l, col) -> Some (S (e.code, l, col)) | _ -> Some (S (e.code, 0, 0))))
                       issues)
            with e -> Error (err_str e)
          in
          let want = match field c (if kind = "Schema" then "warnings" else "issues") with Some (Value.Array (l, _)) -> List.map entry_of l | _ -> [] in
          (match got with
          | Ok g -> check "check" name (multiset_equal want g) (fun () -> "got " ^ String.concat " " (List.map entry_str g))
          | Error m -> check "check" name false (fun () -> m))
      | _ -> ())
    cases

let run ~root ~check =
  schema_cases ~root ~check;
  schema_invalid ~root ~check;
  spec_files ~root ~check;
  stream_typed ~root ~check;
  check_suite ~root ~check
