(* The package suite (test-suite/README.md, "Package suite"):
   packages/cases.haus and packages/rules.haus (packages.md 0.3: rules in a
   package's schema.haus, and the manifest's field `rules`). Each case's file tree is
   written once into a directory named by a digest of the case, under the
   temporary directory, and reused by later runs (nothing is removed). *)

open Haus

let field v k = match v with Value.Record (fs, _) -> List.assoc_opt k fs | _ -> None
let str v k = match field v k with Some (Value.String s) -> s | _ -> failwith ("no string " ^ k)
let str_opt v k = match field v k with Some (Value.String s) -> Some s | _ -> None
let strings v k = match field v k with Some (Value.Array (l, _)) -> List.filter_map (function Value.String s -> Some s | _ -> None) l | _ -> []
let s = function Value.String s -> s | _ -> failwith "not a string"

let rec mkdirs d =
  if not (Sys.file_exists d) then begin
    mkdirs (Filename.dirname d);
    try Unix.mkdir d 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path text =
  mkdirs (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let json_string x =
  let b = Buffer.create 16 in
  Json_out.add_json_string b x;
  Buffer.contents b

(* Write a case's tree into [dir]. *)
let write_tree dir (files : Value.t list) =
  let at p = Filename.concat dir p in
  List.iter
    (fun (f : Value.t) ->
      match f with
      | Value.Variant ("File", [ p; t ], _) -> write_file (at (s p)) (s t)
      | Value.Variant ("Package", [ d; n; v; schema ], _) ->
          write_file (at (s d ^ "/package.haus")) (Printf.sprintf "{ name: %s, version: %s }" (json_string (s n)) (json_string (s v)));
          write_file (at (s d ^ "/schema.haus")) (s schema)
      | Value.Variant ("Npm", [ d; Value.Record (fs, _) ], _) ->
          let member (k, v) =
            match v with
            | Value.String x -> Some (Printf.sprintf "%s: %s" (json_string k) (json_string x))
            | Value.Array (l, _) ->
                Some
                  (Printf.sprintf "%s: {%s}" (json_string k)
                     (String.concat ", " (List.map (fun x -> json_string (s x) ^ ": \"*\"") l)))
            | _ -> None
          in
          write_file (at (s d ^ "/package.json")) ("{" ^ String.concat ", " (List.filter_map member fs) ^ "}")
      | Value.Variant ("Link", [ p; target ], _) ->
          mkdirs (Filename.dirname (at (s p)));
          Unix.symlink (s target) (at (s p))
      | Value.Variant ("Fifo", [ p ], _) ->
          mkdirs (Filename.dirname (at (s p)));
          Unix.mkfifo (at (s p)) 0o644
      | Value.Variant ("Large", [ p; Value.Number n ], _) -> write_file (at (s p)) (String.make (int_of_string n) ' ')
      | Value.Variant ("Mode", _, _) -> ()
      | _ -> failwith ("unknown file entry " ^ Canonical.canonical f))
    files

(* The case's Mode entries: set while the case runs, then the owner's
   permissions given back (so that the tree can be removed). *)
let modes dir (c : Value.t) =
  match field c "files" with
  | Some (Value.Array (l, _)) ->
      List.filter_map (function Value.Variant ("Mode", [ p; m ], _) -> Some (Filename.concat dir (s p), int_of_string ("0o" ^ s m)) | _ -> None) l
  | _ -> []

let base_dir = Filename.concat (Filename.get_temp_dir_name ()) "haus-ocaml-packages"

let tree_for (c : Value.t) =
  let digest = Filename.concat base_dir (Digest.to_hex (Digest.string (Canonical.canonical c))) in
  (* a tree left half-written by an interrupted run is never removed: the
     next free name is used instead *)
  let rec free k =
    let dir = if k = 0 then digest else Printf.sprintf "%s-%d" digest k in
    if Sys.file_exists (dir ^ ".done") || not (Sys.file_exists dir) then dir else free (k + 1)
  in
  let dir = free 0 in
  let marker = dir ^ ".done" in
  if not (Sys.file_exists marker) then begin
    mkdirs dir;
    write_tree dir (match field c "files" with Some (Value.Array (l, _)) -> l | _ -> []);
    write_file marker ""
  end;
  (* the real path: the temporary directory may be reached through a link *)
  Unix.realpath dir

let has_mode c = match field c "files" with Some (Value.Array (l, _)) -> List.exists (function Value.Variant ("Mode", _, _) -> true | _ -> false) l | _ -> false

let run_file ~root ~check ~count name file =
  let cases = Parser.parse_all (In_channel.with_open_bin (Filename.concat root file) In_channel.input_all) in
  check name "the number of cases" (List.length cases = count) (fun () -> Printf.sprintf "%d cases, not %d" (List.length cases) count);
  List.iter
    (fun (c : Value.t) ->
      match c with
      | Value.Variant ("Case", [ c ], _) ->
          let cname = str c "name" in
          if has_mode c && Unix.getuid () = 0 then Printf.printf "skip %s %s: runs as root\n" name cname
          else begin
            let dir = tree_for c in
            let at p = Filename.concat dir p in
            let mode = match field c "mode" with Some (Value.Variant ("Explicit", [ m ], _)) -> m | _ -> Value.Unsafe.record [] in
            let ms = modes dir c in
            List.iter (fun (p, m) -> Unix.chmod p m) ms;
            let result =
              Fun.protect ~finally:(fun () -> List.iter (fun (p, _) -> Unix.chmod p 0o755) ms) @@ fun () ->
              try
                let direct = List.map (fun p -> Packages.read_dir ~display:(Filename.basename p) (at p)) (strings mode "packages") in
                let folders = List.map (fun f -> Packages.read_folder (at f)) (strings mode "folders") in
                let given =
                  { Packages.direct; found = List.concat_map fst folders; skipped = List.concat_map snd folders }
                in
                let entry = Packages.Entry { file = at (str c "root"); root = Option.map at (str_opt c "rootDir") } in
                let compiled = Packages.compile ~given entry in
                (* the ids of the entry file's types and imports (test-suite README, `ids`) *)
                let id_of n =
                  match List.assoc_opt n compiled.entry.defs with
                  | Some d -> Some d.Types.id
                  | None -> Option.map (fun (d : Types.def) -> d.id) (List.assoc_opt n compiled.entry.imports)
                in
                Ok (List.map (fun (p : Packages.pkg) -> p.name ^ "@" ^ p.version) compiled.reached, id_of)
              with
              | Error.Haus_error e -> Error e
              | e -> Error { Error.code = "crash"; message = Printexc.to_string e; place = Error.Nowhere }
            in
            let expect = Option.get (field c "expect") in
            let ok, detail =
              match (expect, result) with
              | Value.Variant ("Ok", [ e ], _), Ok (got, id_of) ->
                  let want = strings e "packages" in
                  let ids = match field e "ids" with Some (Value.Array (l, _)) -> l | _ -> [] in
                  (* every id exact, a file's too (`FileId` is gone) *)
                  let id_ok = function Value.Variant ("Id", [ n; i ], _) -> id_of (s n) = Some (s i) | _ -> false in
                  let bad_ids = List.filter (fun i -> not (id_ok i)) ids in
                  ( want = got && bad_ids = [],
                    fun () ->
                      "got " ^ String.concat " " got
                      ^ String.concat "" (List.map (fun i -> "; id " ^ Canonical.canonical i ^ " is not met") bad_ids) )
              | Value.Variant ("Err", [ e ], _), Error err ->
                  let msg = String.map (fun ch -> if ch = '\\' then '/' else ch) err.message in
                  let contains sub =
                    let n = String.length sub and m = String.length msg in
                    let rec go i = i + n <= m && (String.sub msg i n = sub || go (i + 1)) in
                    go 0
                  in
                  ( err.code = str e "code"
                    && List.for_all contains (strings e "mentions")
                    && not (List.exists contains (strings e "hides")),
                    fun () -> Printf.sprintf "want %s, got %s" (str e "code") (Error.to_string err) )
              | _, Ok (got, _) -> (false, fun () -> "accepted: " ^ String.concat " " got)
              | _, Error err -> (false, fun () -> "rejected: " ^ Error.to_string err)
            in
            check name cname ok detail
          end
      | _ -> ())
    cases

(* The built-in official packages are byte for byte extensions/*/ (packages.md
   §3), and the standard modules spec/std/ (core §13.2). *)
let official ~root ~check =
  let repo = Filename.dirname root in
  let read path = In_channel.with_open_bin (Filename.concat repo path) In_channel.input_all in
  List.iter
    (fun (dir, manifest, schema) ->
      let at f = read (Filename.concat (Filename.concat "extensions" dir) f) in
      check "official-texts" dir (at "package.haus" = manifest && at "schema.haus" = schema) (fun () -> "differs from extensions/" ^ dir))
    Official.all;
  List.iter
    (fun (name, schema) ->
      let path = "spec/std/" ^ name ^ ".schema.haus" in
      check "official-texts" ("std/" ^ name) (read path = schema) (fun () -> "differs from " ^ path))
    Official.std

let run ~root ~check =
  official ~root ~check;
  run_file ~root ~check ~count:105 "packages" "packages/cases.haus";
  run_file ~root ~check ~count:22 "packages-rules" "packages/rules.haus"
