(* The schema-file and rule modes of the fuzz runner (fuzz/README.md,
   "Schema files" and "Rules"). *)

open Haus

let one_line s = String.map (fun c -> if c = '\n' || c = '\r' then ' ' else c) s

(* A schema text, compiled with the official packages built in and no
   other package: a package nothing gives is import-not-found, a file
   import-unavailable. *)
let compile_schema_text (text : string) : unit = ignore (Packages.compile (Packages.Text text))

(* --rule FILE: lines `TYPE HEX`; each value decoded with its official
   package or standard module, the rules in its schema on, then encoded:
   ok <canonical> | err <place> <code> <reason>. *)
let modules =
  [
    ("@haus-fmt/money@1", [ "Money"; "Currency" ]);
    ("@haus-fmt/geo@1", [ "LatLng"; "BBox" ]);
    ("@haus-fmt/net@1", [ "Url"; "HttpUrl"; "Email"; "Ipv4"; "Ipv6"; "Ip" ]);
    ("std/uuid", [ "Uuid" ]);
  ]

let compiled =
  lazy
    (List.map
       (fun (m, types) ->
         let text =
           Printf.sprintf "import %s (%s)\n%s" m (String.concat ", " types)
             (String.concat "\n" (List.map (fun t -> Printf.sprintf "type T%s = %s" t t) types))
         in
         (types, Packages.compile (Packages.Text text)))
       modules)

let rule_line (ty : string) (text : string) : string =
  match List.find_opt (fun (types, _) -> List.mem ty types) (Lazy.force compiled) with
  | None -> "err $ - no such type " ^ ty
  | Some (_, c) -> (
      match Parser.parse_all text with
      | exception Error.Haus_error e -> "err $ - " ^ one_line (Error.to_string e)
      | [ v ] -> (
          let d = Option.get (Packages.find c ("T" ^ ty)) in
          match Decode.decode_value ~cfg:c.config d v with
          | Ok x -> "ok " ^ Canonical.canonical (Decode.encode ~cfg:c.config d x)
          | Error e -> Printf.sprintf "err %s %s %s" e.path e.code (one_line e.message))
      | _ -> "err $ - not a single value")

(* --schema FILE: lines `SUITE TYPE HEX`; the value decoded with the type of
   test-suite/schema/SUITE.schema.haus or fuzz/schema/SUITE.schema.haus and
   encoded (revealing secrets): ok <canonical> | err <place> <code> <reason>. *)
let repo =
  lazy
    (let rec up d n = if n = 0 then d else up (Filename.dirname d) (n - 1) in
     (* ocaml/_build/default/fuzz/runner.exe *)
     up (Unix.realpath Sys.executable_name) 5)

let schemas : (string, (Packages.compiled, string) result) Hashtbl.t = Hashtbl.create 16

let schema_of suite =
  match Hashtbl.find_opt schemas suite with
  | Some s -> s
  | None ->
      let r =
        let candidates =
          [
            Filename.concat (Lazy.force repo) ("test-suite/schema/" ^ suite ^ ".schema.haus");
            Filename.concat (Lazy.force repo) ("fuzz/schema/" ^ suite ^ ".schema.haus");
            Filename.concat (Lazy.force repo) ("test-suite/stream/" ^ suite ^ ".schema.haus");
            Filename.concat (Lazy.force repo) ("test-suite/rules/schemas/" ^ suite ^ ".schema.haus");
          ]
        in
        match List.find_opt Sys.file_exists candidates with
        | None -> Error ("no schema " ^ suite)
        | Some f -> (
            try Ok (Packages.compile (Packages.Text (In_channel.with_open_bin f In_channel.input_all)))
            with e -> Error (Printexc.to_string e))
      in
      Hashtbl.replace schemas suite r;
      r

let schema_line suite ty text =
  match schema_of suite with
  | Error m -> "crash " ^ m
  | Ok c -> (
      match Packages.find c ty with
      | None -> "crash no type " ^ ty
      | Some d -> (
          match Parser.parse_all text with
          | exception Error.Haus_error e -> "err $ - " ^ one_line (Error.to_string e)
          | [ v ] -> (
              match Decode.decode_value ~cfg:c.config d v with
              | Ok x -> "ok " ^ Canonical.canonical (Decode.encode ~cfg:c.config ~reveal_secrets:true d x)
              | Error e -> Printf.sprintf "err %s %s %s" e.path e.code (one_line e.message))
          | _ -> "err $ - not a single value"))

let of_hex h = String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))

let rule_batch (lines : string list) : string list =
  List.map
    (fun l ->
      match String.index_opt l ' ' with
      | Some i -> (try rule_line (String.sub l 0 i) (of_hex (String.sub l (i + 1) (String.length l - i - 1))) with e -> "crash " ^ Printexc.to_string e)
      | None -> (try rule_line l "" with e -> "crash " ^ Printexc.to_string e))
    lines

let schema_batch (lines : string list) : string list =
  List.map
    (fun l ->
      match String.split_on_char ' ' l with
      | [ suite; ty; h ] -> (try schema_line suite ty (of_hex h) with e -> "crash " ^ Printexc.to_string e)
      | [ suite; ty ] -> (try schema_line suite ty "" with e -> "crash " ^ Printexc.to_string e)
      | _ -> "crash bad line")
    lines

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Json_out.add_json_string b s;
  Buffer.contents b

let all_errors_line suite ty mode text =
  let first =
    match mode with
    | "all" -> Some false
    | "first" -> Some true
    | _ -> None
  in
  match first with
  | None -> "crash bad mode " ^ mode
  | Some first -> (
      match schema_of suite with
      | Error m -> "crash " ^ one_line m
      | Ok c -> (
          match Packages.find c ty with
          | None -> "crash no type " ^ suite ^ "." ^ ty
          | Some d ->
              let issues = Decode.read_text ~cfg:c.config ~first ~hints:true d text (fun _ _ -> ()) in
              let entries =
                List.filter_map
                  (function
                    | Decode.Err e ->
                        Some (Printf.sprintf "{\"kind\":\"error\",\"code\":%s,\"place\":%s,\"line\":0,\"column\":0}" (json_string e.code) (json_string e.path))
                    | Decode.Hint (code, path) ->
                        Some (Printf.sprintf "{\"kind\":\"hint\",\"code\":%s,\"place\":%s,\"line\":0,\"column\":0}" (json_string code) (json_string path))
                    | Decode.Syntax e ->
                        let l, col = match e.place with Error.At (l, col) -> (l, col) | _ -> (0, 0) in
                        Some (Printf.sprintf "{\"kind\":\"syntax\",\"code\":%s,\"place\":\"\",\"line\":%d,\"column\":%d}" (json_string e.code) l col)
                    | Decode.Stopped _ -> None)
                  issues
              in
              "ok [" ^ String.concat "," entries ^ "]"))

let all_errors_batch (lines : string list) : string list =
  List.map
    (fun l ->
      match String.split_on_char ' ' l with
      | [ suite; ty; mode; h ] -> (try all_errors_line suite ty mode (of_hex h) with e -> "crash " ^ one_line (Printexc.to_string e))
      | [ suite; ty; mode ] -> (try all_errors_line suite ty mode "" with e -> "crash " ^ one_line (Printexc.to_string e))
      | _ -> "crash bad line")
    lines
