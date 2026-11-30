(* Schema packages and the files of a schema (spec §13.3; the package layer,
   spec/packages.md 0.2).

   Reading is separate from compiling (packages.md §2): [read_dir] and
   [read_folder] are the only functions that look at packages' files, and
   give package values; [make] gives one from plain data. [compile] takes
   package values, the official ones built in, and a schema: a text, or an
   entry file whose relative imports it reads (§13.3, "Resolution"). *)

module A = Schema_ast

let fail_nowhere code msg = raise (Error.Haus_error { code; message = msg; place = Error.Nowhere })
let fail_at (l, c) code msg = Error.raise_at code l c msg

(* ── limits (§13.3, "Files and limits") ── *)

type limits = { manifest : int; schema_file : int; folder_entries : int; schema_files : int }

let default_limits = { manifest = 64 * 1024; schema_file = 1024 * 1024; folder_entries = 4096; schema_files = 256 }

(* ── package values (packages.md §3) ── *)

type pkg = {
  name : string;
  version : string;
  major : string;
  manifest : string;  (** the manifest's text *)
  schema : string;  (** the schema's text *)
  rules_field : Value.t option;  (** the manifest's `rules`, checked when the package is reached *)
  docs : string list option;  (** the rule documents rules/<name>.md it has; [None] for plain data *)
  where : string;  (** how it was given, for messages *)
  official : bool;
}

(* A semantic version (semver.org 2.0.0), in ASCII. *)
let is_semver (v : string) =
  let digit c = c >= '0' && c <= '9' in
  let ident_char c = digit c || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '-' in
  let numeric s = s <> "" && String.for_all digit s && (s = "0" || s.[0] <> '0') in
  let ident ~pre s = s <> "" && String.for_all ident_char s && ((not pre) || not (String.for_all digit s) || numeric s) in
  let core, rest =
    match String.index_opt v '-', String.index_opt v '+' with
    | Some i, Some j when i < j -> (String.sub v 0 i, Some (String.sub v i (String.length v - i)))
    | Some i, None -> (String.sub v 0 i, Some (String.sub v i (String.length v - i)))
    | _, Some j -> (String.sub v 0 j, Some (String.sub v j (String.length v - j)))
    | None, None -> (v, None)
  in
  let core_ok = match String.split_on_char '.' core with [ a; b; c ] -> numeric a && numeric b && numeric c | _ -> false in
  let rest_ok =
    match rest with
    | None -> true
    | Some r ->
        let pre, build =
          if r.[0] = '-' then
            match String.index_opt r '+' with
            | Some j -> (Some (String.sub r 1 (j - 1)), Some (String.sub r (j + 1) (String.length r - j - 1)))
            | None -> (Some (String.sub r 1 (String.length r - 1)), None)
          else (None, Some (String.sub r 1 (String.length r - 1)))
        in
        (match pre with None -> true | Some p -> List.for_all (ident ~pre:true) (String.split_on_char '.' p))
        && match build with None -> true | Some b -> List.for_all (ident ~pre:false) (String.split_on_char '.' b)
  in
  core_ok && rest_ok

let major_of v = match String.index_opt v '.' with Some i -> String.sub v 0 i | None -> v

(* A manifest's text: one record with a valid `name` and `version`
   (§13.3); its `rules` field is checked when the package is reached. *)
let parse_manifest ?(limits = default_limits) ~where (text : string) =
  let bad msg = fail_nowhere "package-manifest" (Printf.sprintf "%s: %s" where msg) in
  if String.length text > limits.manifest then bad (Printf.sprintf "the manifest is larger than %d bytes" limits.manifest);
  let fields =
    match Parser.parse_all text with
    | exception Error.Haus_error e -> bad ("the manifest is no haus value: " ^ Error.to_string e)
    | [ Value.Record fs ] -> fs
    | _ -> bad "a manifest is one record { name, version }"
  in
  let name =
    match List.assoc_opt "name" fields with
    | Some (Value.String n) ->
        if not (Schema_parser.valid_package_name n && String.length n <= 214) then
          bad ("the name " ^ Error.quote n ^ " is no package name: @org/name in lowercase, at most 214 characters");
        n
    | _ -> bad "the manifest has no name string"
  in
  let version =
    match List.assoc_opt "version" fields with
    | Some (Value.String v) ->
        if not (is_semver v) then bad ("the version " ^ Error.quote v ^ " is no semantic version (1.2.0)");
        v
    | _ -> bad "the manifest has no version string"
  in
  (name, version, List.assoc_opt "rules" fields)

(* A package value from plain data (packages.md §3): no files, so no rule
   documents are checked. *)
let make ?(limits = default_limits) ?(where = "a package value") ~manifest ~schema () =
  let name, version, rules = parse_manifest ~limits ~where manifest in
  { name; version; major = major_of version; manifest; schema; rules_field = rules; docs = None; where; official = false }

let officials =
  List.map
    (fun (_, manifest, schema) ->
      let p = make ~where:"built in" ~manifest ~schema () in
      { p with official = true })
    Official.all

(* ── files (§13.3, "Files read", "Spelling") ── *)

type read = Read of string | Missing | Link | Not_regular | Too_large

(* A regular file, opened without following a link at its last name and
   without blocking; its type and identity checked on the opened file.
   OCaml's Unix has no O_NOFOLLOW: the path is lstat'ed first, and the
   opened file must be that file (device and inode). *)
let read_regular ~limit (path : string) : read =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> Missing
  | st when st.st_kind = Unix.S_LNK -> Link
  | st when st.st_kind <> Unix.S_REG -> Not_regular
  | st -> (
      match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_NOCTTY; Unix.O_CLOEXEC ] 0 with
      | exception Unix.Unix_error _ -> Missing
      | fd ->
          Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
              let fst = Unix.fstat fd in
              if fst.st_kind <> Unix.S_REG || fst.st_dev <> st.st_dev || fst.st_ino <> st.st_ino then Not_regular
              else if fst.st_size > limit then Too_large
              else begin
                let b = Buffer.create (max 16 fst.st_size) in
                let chunk = Bytes.create 65536 in
                let rec go total =
                  let n = Unix.read fd chunk 0 (Bytes.length chunk) in
                  if n > 0 then begin
                    Buffer.add_subbytes b chunk 0 n;
                    if total + n > limit then raise Exit;
                    go (total + n)
                  end
                in
                match go 0 with () -> Read (Buffer.contents b) | exception Exit -> Too_large
              end))

(* The names a directory lists, or [None] when it can't be listed. *)
let list_dir path = match Sys.readdir path with a -> Some (Array.to_list a) | exception Sys_error _ -> None

let lists path name = match list_dir path with Some l -> List.mem name l | None -> false
let is_link path = match Unix.lstat path with st -> st.st_kind = Unix.S_LNK | exception Unix.Unix_error _ -> false
let is_dir path = match Unix.stat path with st -> st.st_kind = Unix.S_DIR | exception Unix.Unix_error _ -> false

let real path = match Unix.realpath path with p -> Some p | exception Unix.Unix_error _ -> None

(* A path's names, from a real (absolute) path. *)
let segments p = String.split_on_char '/' p |> List.filter (( <> ) "")

(* [p] relative to [base], both real paths: `a/b`, `../x`, `.`. *)
let relative ~base p =
  let rec drop a b = match (a, b) with x :: a', y :: b' when x = y -> drop a' b' | _ -> (a, b) in
  let up, down = drop (segments base) (segments p) in
  match List.map (fun _ -> "..") up @ down with [] -> "." | l -> String.concat "/" l

(* ── the package.json beside a package (packages.md §4): read leniently,
   only for its version ── *)

let json_version (text : string) : string option =
  (* a small JSON reader: the top-level object's "version" string *)
  let n = String.length text in
  let i = ref 0 in
  let ws () = while !i < n && (text.[!i] = ' ' || text.[!i] = '\t' || text.[!i] = '\n' || text.[!i] = '\r') do incr i done in
  let expect c = ws (); if !i < n && text.[!i] = c then incr i else raise Exit in
  let str () =
    expect '"';
    let b = Buffer.create 16 in
    let rec go () =
      if !i >= n then raise Exit;
      match text.[!i] with
      | '"' -> incr i
      | '\\' ->
          if !i + 1 >= n then raise Exit;
          (match text.[!i + 1] with
          | '"' -> Buffer.add_char b '"' | '\\' -> Buffer.add_char b '\\' | '/' -> Buffer.add_char b '/'
          | 'b' -> Buffer.add_char b '\b' | 'f' -> Buffer.add_char b '\012' | 'n' -> Buffer.add_char b '\n'
          | 'r' -> Buffer.add_char b '\r' | 't' -> Buffer.add_char b '\t'
          | 'u' -> if !i + 5 >= n then raise Exit; i := !i + 4; Buffer.add_char b '?'
          | _ -> raise Exit);
          i := !i + 2;
          go ()
      | c when Char.code c < 0x20 -> raise Exit
      | c -> Buffer.add_char b c; incr i; go ()
    in
    go ();
    Buffer.contents b
  in
  let rec value () : [ `S of string | `O ] =
    ws ();
    if !i >= n then raise Exit;
    match text.[!i] with
    | '"' -> `S (str ())
    | '{' ->
        incr i; ws ();
        if !i < n && text.[!i] = '}' then incr i
        else begin
          let rec members () =
            ignore (str ()); expect ':'; ignore (value ()); ws ();
            if !i < n && text.[!i] = ',' then (incr i; members ()) else expect '}'
          in
          members ()
        end;
        `O
    | '[' ->
        incr i; ws ();
        if !i < n && text.[!i] = ']' then incr i
        else begin
          let rec items () = ignore (value ()); ws (); if !i < n && text.[!i] = ',' then (incr i; items ()) else expect ']' in
          items ()
        end;
        `O
    | _ ->
        let st = !i in
        while !i < n && not (List.mem text.[!i] [ ','; '}'; ']'; ' '; '\t'; '\n'; '\r' ]) do incr i done;
        let w = String.sub text st (!i - st) in
        if w = "true" || w = "false" || w = "null" || (w <> "" && Option.is_some (float_of_string_opt w)) then `O else raise Exit
  in
  try
    ws ();
    if !i >= n || text.[!i] <> '{' then raise Exit;
    incr i;
    let version = ref None in
    ws ();
    if !i < n && text.[!i] = '}' then incr i
    else begin
      let rec members () =
        let k = str () in
        expect ':';
        (match value () with `S s when k = "version" -> version := Some s | _ -> if k = "version" then version := None);
        ws ();
        if !i < n && text.[!i] = ',' then (incr i; members ()) else expect '}'
      in
      members ()
    end;
    ws ();
    if !i <> n then raise Exit;
    !version
  with Exit -> None

(* ── reading packages from directories (packages.md §2) ── *)

type skipped = { sdisplay : string; sname : string option; sreason : string }

(* The package in directory [dir]; [display] names it in messages. *)
let read_dir ?(limits = default_limits) ~display (dir : string) : pkg =
  let entries = match list_dir dir with Some l -> l | None -> fail_nowhere "import-not-found" (display ^ " can't be listed") in
  let file name = Filename.concat dir name in
  if not (List.mem "package.haus" entries) then fail_nowhere "import-not-found" (display ^ " has no package.haus");
  let manifest =
    match read_regular ~limit:limits.manifest (file "package.haus") with
    | Read t -> t
    | Link -> fail_nowhere "package-path" (display ^ "/package.haus is a symbolic link: it is not read")
    | Not_regular | Missing -> fail_nowhere "package-path" (display ^ "/package.haus is not a regular file: it is not read")
    | Too_large -> fail_nowhere "package-manifest" (Printf.sprintf "%s/package.haus is larger than %d bytes" display limits.manifest)
  in
  let name, version, rules = parse_manifest ~limits ~where:(display ^ "/package.haus") manifest in
  if not (List.mem "schema.haus" entries) then fail_nowhere "import-not-found" (display ^ " has no schema.haus");
  let schema =
    match read_regular ~limit:limits.schema_file (file "schema.haus") with
    | Read t -> t
    | Link -> fail_nowhere "package-path" (display ^ "/schema.haus is a symbolic link: it is not read")
    | Not_regular | Missing -> fail_nowhere "package-path" (display ^ "/schema.haus is not a regular file: it is not read")
    | Too_large -> fail_nowhere "file-too-large" (Printf.sprintf "%s/schema.haus is larger than %d bytes" display limits.schema_file)
  in
  (* the rule documents it has: regular files rules/<name>.md, looked at, not read *)
  let docs =
    if List.mem "rules" entries && (not (is_link (file "rules"))) && is_dir (file "rules") then
      match list_dir (file "rules") with
      | None -> []
      | Some l ->
          List.filter_map
            (fun f ->
              if Filename.check_suffix f ".md" then
                match Unix.lstat (Filename.concat (file "rules") f) with
                | st when st.st_kind = Unix.S_REG -> Some (Filename.chop_suffix f ".md")
                | _ -> None
                | exception Unix.Unix_error _ -> None
              else None)
            l
    else []
  in
  (* the version of a package.json beside it, read leniently *)
  (if List.mem "package.json" entries then
     match read_regular ~limit:(1024 * 1024) (file "package.json") with
     | Read t -> (
         match json_version t with
         | Some v when v <> version ->
             let shown = if is_semver v then v else "a version that is no semantic version" in
             fail_nowhere "package-version"
               (Printf.sprintf "%s: package.haus says %s, the package.json next to it %s" display version shown)
         | _ -> ())
     | _ -> ());
  { name; version; major = major_of version; manifest; schema; rules_field = rules; docs = Some docs; where = display; official = false }

(* A folder whose subdirectories with a package.haus are packages; the
   others' broken ones are skipped, named by the folder's real last name. *)
let read_folder ?(limits = default_limits) (folder : string) : pkg list * skipped list =
  let rp = match real folder with Some p -> p | None -> fail_nowhere "import-not-found" ("the folder of packages " ^ Error.quote folder ^ " can't be found") in
  let last = Filename.basename rp in
  let entries = match list_dir rp with Some l -> List.sort compare l | None -> fail_nowhere "import-not-found" (last ^ " can't be listed") in
  if List.length entries > limits.folder_entries then
    fail_nowhere "too-many-files" (Printf.sprintf "the folder %s has more than %d entries" last limits.folder_entries);
  let pkgs = ref [] and skipped = ref [] in
  List.iter
    (fun e ->
      let dir = Filename.concat rp e in
      if is_dir dir && lists dir "package.haus" then
        let display = last ^ "/" ^ e in
        match read_dir ~limits ~display dir with
        | p -> pkgs := p :: !pkgs
        | exception Error.Haus_error err ->
            let name = match read_regular ~limit:limits.manifest (Filename.concat dir "package.haus") with
              | Read t -> (try let n, _, _ = parse_manifest ~limits ~where:display t in Some n with _ -> None)
              | _ -> None in
            skipped := { sdisplay = display; sname = name; sreason = err.message } :: !skipped)
    entries;
  (List.rev !pkgs, List.rev !skipped)

(* ── compiling (packages.md §3, §7) ── *)

type given = { direct : pkg list; found : pkg list; skipped : skipped list }

let no_packages = { direct = []; found = []; skipped = [] }

type source =
  | Text of string  (** a schema text: no relative imports *)
  | Entry of { file : string; root : string option }  (** an entry file, and the build's root option *)

type missing = { mtype : string; mrule : string }

exception Missing_rule of Error.t * missing list

type compiled = {
  app : Schema.checked list;  (** the application's schema files, the entry first *)
  entry : Schema.checked;
  reached : pkg list;  (** the packages the schema reaches, by name *)
  config : Decode.config;
  warnings : Schema.warning list;
}

let same_package a b = a.manifest = b.manifest && a.schema = b.schema

(* The packages of a compile, one per name. *)
let registry (g : given) : (string, pkg) Hashtbl.t =
  let t = Hashtbl.create 16 in
  let official_of n = List.find_opt (fun p -> p.name = n) officials in
  let add p =
    (match official_of p.name with
    | Some o when not (same_package o p) ->
        fail_nowhere "duplicate-package"
          (Printf.sprintf "%s, given as %s, is not the built-in official package %s: an official package can't be replaced" p.name p.where o.name)
    | _ -> ());
    match Hashtbl.find_opt t p.name with
    | Some q when not (same_package p q) ->
        fail_nowhere "duplicate-package"
          (Printf.sprintf "two packages named %s: %s (%s) and %s (%s)" p.name q.version q.where p.version p.where)
    | _ -> Hashtbl.replace t p.name p
  in
  List.iter add g.direct;
  let direct_names = List.map (fun p -> p.name) g.direct in
  List.iter (fun p -> if not (List.mem p.name direct_names) then add p) g.found;
  List.iter (fun p -> if not (Hashtbl.mem t p.name) then Hashtbl.replace t p.name p) officials;
  t

let rule_name_ok r =
  String.length r > 0 && r.[0] >= 'a' && r.[0] <= 'z'
  && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-') r

(* The manifest's `rules` field, on a package that is reached (§4). *)
let check_rules (p : pkg) (exports : Schema.exports) =
  match p.rules_field with
  | None -> ()
  | Some field ->
      let bad msg = fail_nowhere "package-manifest" (Printf.sprintf "%s (%s): %s" p.name p.where msg) in
      let fs = match field with Value.Record fs -> fs | _ -> bad "its rules field is no record of type names to rule names" in
      List.iter
        (fun (ty, r) ->
          let rule = match r with Value.String s -> s | _ -> bad ("the rule of " ^ Error.quote ty ^ " is no string") in
          (match Hashtbl.find_opt exports ty with
          | None -> bad ("its rules field names " ^ Error.quote ty ^ ", which its schema doesn't define")
          | Some d ->
              if d.Types.arity > 0 then bad ("its rules field names " ^ Error.quote ty ^ ", which has parameters");
              if d.is_stream then bad ("its rules field names " ^ Error.quote ty ^ ", which is a Stream"));
          if not (rule_name_ok rule) then bad ("the rule name " ^ Error.quote rule ^ " is not [a-z][a-z0-9-]*");
          match p.docs with
          | Some docs when not (List.mem rule docs) -> bad ("the rule " ^ rule ^ " has no document rules/" ^ rule ^ ".md")
          | _ -> ())
        fs;
      List.iter
        (fun (ty, r) -> match (Hashtbl.find_opt exports ty, r) with Some d, Value.String s -> d.Types.rule <- Some s | _ -> ())
        fs

type state = Loading | Done of Schema.exports

let compile ?(limits = default_limits) ?(given = no_packages) ?(shape_only = []) ?(with_rule = [])
    ?(codecs : (string * Decode.codec) list = []) (source : source) : compiled =
  let reg = registry given in
  let pkg_state : (string, state) Hashtbl.t = Hashtbl.create 16 in
  let reached = ref [] in
  let warnings = ref [] in
  (* a package's types, compiled once *)
  let rec package_exports (i : A.import) name major : Schema.exports =
    match Hashtbl.find_opt reg name with
    | None ->
        let skipped = List.filter (fun s -> s.sname = None || s.sname = Some name) given.skipped in
        let note =
          match skipped with
          | [] -> ""
          | l -> "; skipped in the folders given: " ^ String.concat ", " (List.map (fun s -> s.sdisplay ^ " (" ^ s.sreason ^ ")") l)
        in
        fail_at i.ipos "import-not-found" ("no package " ^ name ^ " was given to the build" ^ note)
    | Some p -> (
        (match major with
        | Some m when m <> p.major ->
            fail_at i.ipos "import-version" (Printf.sprintf "the import asks for %s@%s, and the package given is %s %s" name m name p.version)
        | _ -> ());
        match Hashtbl.find_opt pkg_state name with
        | Some (Done ex) -> ex
        | Some Loading -> fail_at i.ipos "import-cycle" ("the packages import each other in a cycle, through " ^ name)
        | None ->
            Hashtbl.replace pkg_state name Loading;
            let resolve (j : A.import) =
              match j.module_ with
              | A.Std n -> Schema.std_module j.ipos n
              | A.Package (n, m) -> package_exports j n m
              | A.Path _ -> fail_at j.ipos "package-path" (Printf.sprintf "%s's schema.haus imports a file: a package imports other packages by name" p.name)
            in
            if String.length p.schema > limits.schema_file then
              fail_at i.ipos "file-too-large" (Printf.sprintf "the schema of %s is larger than %d bytes" p.name limits.schema_file);
            let c = Schema.check ~package:(p.name, p.major) ~id_prefix:(p.name ^ "@" ^ p.major) ~resolve (Schema_parser.parse p.schema) in
            let ex = Schema.exports_of c in
            check_rules p ex;
            Hashtbl.replace pkg_state name (Done ex);
            reached := p :: !reached;
            ex)
  in
  let app = ref [] in
  let check_file ~id_prefix ~resolve_path text =
    let resolve (j : A.import) =
      match j.module_ with
      | A.Std n -> Schema.std_module j.ipos n
      | A.Package (n, m) -> package_exports j n m
      | A.Path p -> resolve_path j p
    in
    let c = Schema.check ~id_prefix ~resolve (Schema_parser.parse text) in
    app := c :: !app;
    warnings := !warnings @ c.warnings;
    c
  in
  let entry =
    match source with
    | Text text ->
        check_file ~id_prefix:"app" text ~resolve_path:(fun j _ ->
            fail_at j.ipos "import-unavailable" "this schema is a text without files: only standard modules and packages can be imported")
    | Entry { file; root } ->
        let entry_real = match real file with Some p -> p | None -> fail_nowhere "import-not-found" ("the schema file " ^ Error.quote file ^ " can't be found") in
        let entry_dir = Filename.dirname entry_real in
        let root_real =
          match root with
          | None -> entry_dir
          | Some r ->
              let r = if Filename.is_relative r then Filename.concat entry_dir r else r in
              let rr = match real r with Some p -> p | None -> fail_nowhere "import-outside-root" "the root option names no directory" in
              let rs = segments rr and es = segments entry_dir in
              let rec prefix a b = match (a, b) with [], _ -> true | x :: a', y :: b' -> x = y && prefix a' b' | _ -> false in
              if not (prefix rs es) then fail_nowhere "import-outside-root" "the root option doesn't contain the entry file";
              rr
        in
        let files : (string, state) Hashtbl.t = Hashtbl.create 16 in
        let count = ref 0 in
        let read_schema ~display ~(at : A.import option) path =
          incr count;
          if !count > limits.schema_files then
            (match at with
            | Some j -> fail_at j.ipos "too-many-files" (Printf.sprintf "the schema reaches more than %d schema files" limits.schema_files)
            | None -> fail_nowhere "too-many-files" "too many schema files");
          let err code msg = match at with Some j -> fail_at j.ipos code msg | None -> fail_nowhere code msg in
          match read_regular ~limit:limits.schema_file path with
          | Read t -> t
          | Too_large -> err "file-too-large" (Printf.sprintf "%s is larger than %d bytes: it is not read" display limits.schema_file)
          | Link -> err "import-not-found" (display ^ " is a symbolic link, which a relative import never follows")
          | Not_regular | Missing -> err "import-not-found" (display ^ " is not a regular file")
        in
        let rec load ~id_prefix ~(at : A.import option) path : Schema.checked =
          let display = relative ~base:root_real path in
          let text = read_schema ~display ~at path in
          Hashtbl.replace files path Loading;
          let dir = Filename.dirname path in
          let c = check_file ~id_prefix text ~resolve_path:(fun j p -> relative_import dir j p) in
          Hashtbl.replace files path (Done (Schema.exports_of c));
          c
        and relative_import dir (j : A.import) (p : string) : Schema.exports =
          let names = String.split_on_char '/' p in
          let ups = List.length (List.filter (( = ) "..") names) in
          let down = List.filter (fun n -> n <> "." && n <> "..") names in
          (* 1. above the root, on the text *)
          let depth = List.length (segments dir) - List.length (segments root_real) in
          if ups > depth then fail_at j.ipos "import-outside-root" ("the import " ^ p ^ " goes above the build's root");
          let base = List.fold_left (fun d _ -> Filename.dirname d) dir (List.init ups Fun.id) in
          (* 2. the walk down, each name as its directory lists it, none a link *)
          let rec walk d = function
            | [] -> d
            | [ last ] ->
                let fname = last ^ ".schema.haus" in
                (match list_dir d with
                | None -> fail_at j.ipos "import-not-found" (Printf.sprintf "%s: a directory on its path can't be listed" p)
                | Some l -> if not (List.mem fname l) then fail_at j.ipos "import-not-found" (Printf.sprintf "%s: no file %s" p fname));
                let f = Filename.concat d fname in
                if is_link f then fail_at j.ipos "import-not-found" (Printf.sprintf "%s: %s is a symbolic link, which a relative import never follows" p fname);
                f
            | n :: rest ->
                (match list_dir d with
                | None -> fail_at j.ipos "import-not-found" (Printf.sprintf "%s: a directory on its path can't be listed" p)
                | Some l -> if not (List.mem n l) then fail_at j.ipos "import-not-found" (Printf.sprintf "%s: no directory %s" p n));
                let sub = Filename.concat d n in
                if is_link sub then fail_at j.ipos "import-not-found" (Printf.sprintf "%s: %s is a symbolic link, which a relative import never follows" p n);
                if not (is_dir sub) then fail_at j.ipos "import-not-found" (Printf.sprintf "%s: %s is no directory" p n);
                walk sub rest
          in
          let target = walk base down in
          (* 3. a target in a package's directory: from its directory up to the root *)
          let rec up d =
            (match list_dir d with
            | None -> fail_at j.ipos "import-not-found" (Printf.sprintf "%s: whether it is in a package's directory can't be checked" p)
            | Some l ->
                if List.mem "package.haus" l then
                  fail_at j.ipos "package-path" (Printf.sprintf "%s is in a package's directory (%s): import the package by name" p (relative ~base:root_real d)));
            if List.length (segments d) > List.length (segments root_real) then up (Filename.dirname d)
          in
          up (Filename.dirname target);
          (* 4. the file *)
          match Hashtbl.find_opt files target with
          | Some (Done ex) -> ex
          | Some Loading -> fail_at j.ipos "import-cycle" ("the schema files import each other in a cycle, through " ^ p)
          | None ->
              let id = "file:" ^ relative ~base:root_real (Filename.chop_suffix target ".schema.haus") in
              Schema.exports_of (load ~id_prefix:id ~at:(Some j) target)
        in
        load ~id_prefix:("file:" ^ relative ~base:root_real (Filename.remove_extension (Filename.remove_extension entry_real))) ~at:None entry_real
  in
  let app = List.rev !app in
  (* the types the application's definitions reach (packages.md §7) *)
  let seen = Hashtbl.create 64 in
  let reached_defs = ref [] in
  let rec visit_def (d : Types.def) =
    if not (Hashtbl.mem seen d.id) then begin
      Hashtbl.replace seen d.id ();
      reached_defs := d :: !reached_defs;
      visit d.body
    end
  and visit (e : Types.rexpr) =
    match e with
    | Types.Par _ -> ()
    | Builtin (_, args) -> List.iter visit args
    | Ref (d, args) -> visit_def d; List.iter visit args
    | Rec r -> List.iter (function Types.RField f -> visit f.fty | RSpread (d, _) -> visit_def d) r.members
    | Var v -> List.iter (function Types.RCase c -> List.iter visit c.cargs | RVSpread (d, _) -> visit_def d) v.alts
  in
  List.iter (fun (c : Schema.checked) -> List.iter (fun (_, d) -> visit_def d) c.defs) app;
  let shape d = match d.Types.package with Some (n, _) -> List.mem n shape_only | None -> false in
  let impl (d : Types.def) =
    match d.rule with
    | Some r when not (shape d) -> (
        match Rules.find d.id r with
        | Some f -> Some f
        | None -> if List.mem d.id with_rule then Some (fun _ -> None) else None)
    | _ -> None
  in
  let missing =
    List.filter_map
      (fun (d : Types.def) -> match d.rule with Some r when (not (shape d)) && impl d = None -> Some { mtype = d.id; mrule = r } | _ -> None)
      !reached_defs
    |> List.sort (fun a b -> compare a.mtype b.mtype)
  in
  if missing <> [] then begin
    let msg =
      String.concat "; "
        (List.map
           (fun m ->
             Printf.sprintf "%s has the rule %s, and this program has no implementation of it: add the package's rule (withRule), or take the package shape-only (shapeOnly)" m.mtype m.mrule)
           missing)
    in
    raise (Missing_rule ({ code = "missing-rule"; message = msg; place = Error.Nowhere }, missing))
  end;
  let config = { Decode.rule_of = impl; codec_of = (fun id -> List.assoc_opt id codecs) } in
  {
    app;
    entry;
    reached = List.sort (fun a b -> compare a.name b.name) !reached;
    config;
    warnings = !warnings;
  }

let find (c : compiled) name = Schema.find c.entry name
