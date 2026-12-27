(* Schema packages and the files of a schema (spec §13.3; the package layer,
   spec/packages.md 0.3).

   Reading is separate from compiling (packages.md §2): [read_dir] and
   [read_folder] are the only functions that look at packages' files, and
   give package values; [make] gives one from plain data. [compile] takes
   package values, the official ones built in, and a schema: a text, or an
   entry file whose relative imports it reads (§13.3, "Resolution"). A
   package's rules are in its schema.haus, in the rule language (§6), and
   checked like every schema file's. *)

module A = Schema_ast
module Hashtbl = Ptbl

let fail_nowhere code msg = raise (Error.Haus_error { code; message = msg; place = Error.Nowhere })
let fail_at (l, c) code msg = Error.raise_at code l c msg

(* ── limits (§13.3, "Files and limits") ── *)

type limits = {
  manifest : int;
  schema_file : int;
  folder_entries : int;
  schema_files : int;
  texts : int;  (** the bytes of all the schema files, manifests and package.json files of a build together, read or given *)
  listed_entries : int;  (** the entries of all the directories a build lists, folders of packages left out *)
}

let default_limits =
  {
    manifest = 64 * 1024;
    schema_file = 1024 * 1024;
    folder_entries = 4096;
    schema_files = 256;
    texts = 16 * 1024 * 1024;
    listed_entries = 1024 * 1024;
  }

(* ── package values (packages.md §3) ── *)

type pkg = {
  name : string;
  version : string;
  major : string;
  manifest : string;  (** the manifest's text *)
  schema : string;  (** the schema's text *)
  rules_field : bool;  (** the manifest has the field `rules` of packages.md 0.2: package-manifest when reached *)
  where : string;  (** how it was given, for messages *)
  official : bool;
  by_dir : bool;
      (** given by its directory or as a tree ([read_dir], [read_tree]), or the entry file's package: used
          instead of a copy found in a folder *)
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
   (§13.3), and whether it has the field `rules`, which is reported when the
   package is reached (§4). *)
let rec parse_manifest ?(limits = default_limits) ?(reserved = true) ~where (text : string) =
  let bad msg = fail_nowhere "package-manifest" (Printf.sprintf "%s: %s" where msg) in
  if String.length text > limits.manifest then bad (Printf.sprintf "the manifest is larger than %d bytes" limits.manifest);
  let fields =
    match Parser.parse_all text with
    | exception Error.Haus_error e -> bad ("the manifest is no haus value: " ^ Error.to_string e)
    | [ Value.Record (fs, _) ] -> fs
    | _ -> bad "a manifest is one record { name, version }"
  in
  let name =
    match List.assoc_opt "name" fields with
    | Some (Value.String n) ->
        if not (Schema_parser.valid_package_name n && String.length n <= 214) then
          bad ("the name " ^ Error.quote n ^ " is no package name: @org/name in lowercase, at most 214 characters");
        (* the scope @haus-fmt/ is the official packages' (core §13.3,
           packages.md §3): another name in it breaks the rules of a name *)
        if reserved && String.starts_with ~prefix:"@haus-fmt/" n && not (List.mem n (Lazy.force official_names)) then
          bad
            ("the name " ^ Error.quote n
           ^ " is in the scope @haus-fmt/, which is reserved for the official packages built into haus, and is not one of them");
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
  (name, version, List.mem_assoc "rules" fields)

(* The names of the official packages built in. *)
and official_names =
  lazy
    (List.map
       (fun (_, manifest, _) ->
         let n, _, _ = parse_manifest ~reserved:false ~where:"built in" manifest in
         n)
       Official.all)

(* A package value from plain data (packages.md §3). *)
let make ?(limits = default_limits) ?(where = "a package value") ~manifest ~schema () =
  let name, version, rules_field = parse_manifest ~limits ~where manifest in
  Schema_parser.check_size schema;
  { name; version; major = major_of version; manifest; schema; rules_field; where; official = false; by_dir = false }

let officials =
  List.map
    (fun (_, manifest, schema) ->
      let p = make ~where:"built in" ~manifest ~schema () in
      { p with official = true })
    Official.all

(* ── files (§13.3, "Files read", "Spelling") ── *)

type read = Read of string | Missing | Link | Not_regular | Too_large of int  (** its size, as far as it is known *)

(* A regular file, opened without following a link at its last name and
   without blocking; its type and identity checked on the opened file.
   OCaml's Unix has no O_NOFOLLOW: the path is lstat'ed first, and the
   opened file must be that file (device and inode). *)
(* OCaml's Unix has no openat, so the walk down a relative import's names
   can't be made on handles (§13.3, "walk-by-handle"). Where the system
   gives an open handle's path (Linux: /proc/self/fd/N), the file opened
   must be the one whose real path was checked, [expect]; elsewhere (macOS)
   no such check exists, and a directory on the path swapped for a link
   between the walk and the open can still be followed (ocaml/README.md). *)
let proc_fd = try Sys.is_directory "/proc/self/fd" with Sys_error _ -> false

let opened_path (fd : Unix.file_descr) : string option =
  if not proc_fd then None
  else
    (* a file descriptor is an int on Unix *)
    let n : int = Obj.magic fd in
    try Some (Unix.readlink (Printf.sprintf "/proc/self/fd/%d" n)) with Unix.Unix_error _ -> None

let read_regular ?expect ~limit (path : string) : read =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> Missing
  | st when st.st_kind = Unix.S_LNK -> Link
  | st when st.st_kind <> Unix.S_REG -> Not_regular
  | st -> (
      match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_NOCTTY; Unix.O_CLOEXEC ] 0 with
      | exception Unix.Unix_error _ -> Missing
      | fd -> (
          let close () = try Unix.close fd with Unix.Unix_error _ -> () in
          try
            Fun.protect ~finally:close (fun () ->
              let fst = Unix.fstat fd in
              let moved =
                match (expect, opened_path fd) with Some e, Some got -> got <> e | _ -> false
              in
              if fst.st_kind <> Unix.S_REG || fst.st_dev <> st.st_dev || fst.st_ino <> st.st_ino || moved then Not_regular
              else if fst.st_size > limit then Too_large fst.st_size
              else begin
                let b = Buffer.create (max 16 fst.st_size) in
                let chunk = Bytes.create 65536 in
                let rec go total =
                  (* at most one byte past the limit, for a file that grew *)
                  let n = Unix.read fd chunk 0 (min (Bytes.length chunk) (limit + 1 - total)) in
                  if total + n > limit then Too_large (total + n)
                  else if n > 0 then begin
                    Buffer.add_subbytes b chunk 0 n;
                    go (total + n)
                  end
                  else Read (Buffer.contents b)
                in
                go 0
              end)
          with Unix.Unix_error _ -> Missing))

(* The names a directory lists, read one at a time and at most [limit + 1]
   of them, or [None] when it can't be listed. *)
let list_dir ~limit path =
  match Unix.opendir path with
  | exception Unix.Unix_error _ -> None
  | d ->
      Fun.protect ~finally:(fun () -> try Unix.closedir d with Unix.Unix_error _ -> ()) @@ fun () ->
      let rec go acc n =
        if n > limit then Some acc
        else
          match Unix.readdir d with
          | exception End_of_file -> Some acc
          | exception Unix.Unix_error _ -> None
          | "." | ".." -> go acc n
          | e -> go (e :: acc) (n + 1)
      in
      go [] 0

let is_link path = match Unix.lstat path with st -> st.st_kind = Unix.S_LNK | exception Unix.Unix_error _ -> false
let is_dir path = match Unix.stat path with st -> st.st_kind = Unix.S_DIR | exception Unix.Unix_error _ -> false

let real path = match Unix.realpath path with p -> Some p | exception Unix.Unix_error _ -> None

(* What a build has read, counted together (§13.3, "Files and limits"): it
   stops at the byte or the entry over a limit, too-many-files, before the
   rest is read. *)
type build = {
  limits : limits;
  mutable texts_left : int;
  mutable entries_left : int;
  listings : (string, (string, unit) Hashtbl.t option) Hashtbl.t;  (** what each directory lists, by its path *)
}

(* A build over a limit of all its files together, with the message: no
   package is skipped for it, as for a mistake of its own. *)
exception Over of string

let over_nowhere f = try f () with Over msg -> fail_nowhere "too-many-files" msg

let new_build limits =
  { limits; texts_left = limits.texts; entries_left = limits.listed_entries; listings = Hashtbl.create 16 }

(* Counts a text of [n] bytes, read or given. *)
let count_text b n =
  if n > b.texts_left then raise (Over (Printf.sprintf "the files of the build have more than %d bytes together" b.limits.texts));
  b.texts_left <- b.texts_left - n

(* What [read] gives of a file of at most [limit] bytes, counted. A file over
   its own limit too is too large itself. *)
let read_counted b ~limit (read : limit:int -> read) : read =
  match read ~limit:(min limit b.texts_left) with
  | Read t ->
      count_text b (String.length t);
      Read t
  | Too_large size when size <= limit ->
      count_text b size;
      Too_large size
  | r -> r

(* The names that [list] gives of a directory, counted. *)
let list_counted b (list : limit:int -> string list option) =
  let names = list ~limit:b.entries_left in
  let n = List.length (Option.value names ~default:[]) in
  if n > b.entries_left then
    raise (Over (Printf.sprintf "the directories to look names up in have more than %d entries together" b.limits.listed_entries));
  b.entries_left <- b.entries_left - n;
  names

(* Whether the directory [dir] (a real path), listed once, lists a name;
   [None] when it can't be listed. *)
let listed b dir : (string -> bool) option =
  let names =
    match Hashtbl.find_opt b.listings dir with
    | Some l -> l
    | None ->
        let set names =
          let t = Hashtbl.create 16 in
          List.iter (fun n -> Hashtbl.replace t n ()) names;
          t
        in
        let l = Option.map set (list_counted b (fun ~limit -> list_dir ~limit dir)) in
        Hashtbl.replace b.listings dir l;
        l
  in
  Option.map (fun t name -> Hashtbl.mem t name) names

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

(* A package's files as code provides them (packages.md §2, "file-tree"):
   the names its top lists, [None] when it can't be listed, of which [limit
   + 1] are enough, and a file at its top read under a limit. A directory on
   disk is one ([dir_tree]); a tree that holds no links ([files_tree]) is
   another. *)
type tree = { entries : limit:int -> string list option; read : limit:int -> string -> read }

let dir_tree (dir : string) : tree =
  let rdir = real dir in
  {
    entries = (fun ~limit -> list_dir ~limit dir);
    read =
      (fun ~limit name ->
        read_regular ?expect:(Option.map (fun d -> Filename.concat d name) rdir) ~limit (Filename.concat dir name));
  }

(* A tree of plain files, by name: no links, every file regular. *)
let files_tree (files : (string * string) list) : tree =
  {
    entries = (fun ~limit:_ -> Some (List.map fst files));
    read =
      (fun ~limit name ->
        match List.assoc_opt name files with
        | None -> Missing
        | Some t -> if String.length t > limit then Too_large (String.length t) else Read t);
  }

(* The package of a tree whose top [has] a name, read for the build [b].
   [named] gets the name of its manifest once that is read. *)
let read_package b ~display ?(named = ignore) ~(has : string -> bool) (t : tree) : pkg =
  let limits = b.limits in
  let read ~limit name = read_counted b ~limit (fun ~limit -> t.read ~limit name) in
  if not (has "package.haus") then fail_nowhere "import-not-found" (display ^ " has no package.haus");
  let manifest =
    match read ~limit:limits.manifest "package.haus" with
    | Read t -> t
    | Link -> fail_nowhere "package-path" (display ^ "/package.haus is a symbolic link: it is not read")
    | Not_regular | Missing -> fail_nowhere "package-path" (display ^ "/package.haus is not a regular file: it is not read")
    | Too_large _ -> fail_nowhere "package-manifest" (Printf.sprintf "%s/package.haus is larger than %d bytes" display limits.manifest)
  in
  let name, version, rules_field = parse_manifest ~limits ~where:(display ^ "/package.haus") manifest in
  named name;
  if not (has "schema.haus") then fail_nowhere "import-not-found" (display ^ " has no schema.haus");
  let schema =
    match read ~limit:limits.schema_file "schema.haus" with
    | Read t -> t
    | Link -> fail_nowhere "package-path" (display ^ "/schema.haus is a symbolic link: it is not read")
    | Not_regular | Missing -> fail_nowhere "package-path" (display ^ "/schema.haus is not a regular file: it is not read")
    | Too_large _ -> fail_nowhere "file-too-large" (Printf.sprintf "%s/schema.haus is larger than %d bytes" display limits.schema_file)
  in
  (* the version of a package.json beside it, read leniently *)
  (if has "package.json" then
     match read ~limit:(1024 * 1024) "package.json" with
     | Read t -> (
         match json_version t with
         | Some v when v <> version ->
             let shown = if is_semver v then v else "a version that is no semantic version" in
             fail_nowhere "package-version"
               (Printf.sprintf "%s: package.haus says %s, the package.json next to it %s" display version shown)
         | _ -> ())
     | _ -> ());
  { name; version; major = major_of version; manifest; schema; rules_field; where = display; official = false; by_dir = true }

(* The package of a tree; [display] names it in messages. A package given
   as a tree, as one given by its directory, is used instead of a copy of
   its name found in a folder (packages.md §2, "tree-wins"). *)
let read_tree ?(limits = default_limits) ~display (t : tree) : pkg =
  over_nowhere @@ fun () ->
  let b = new_build limits in
  match list_counted b t.entries with
  | None -> fail_nowhere "import-not-found" (display ^ " can't be listed")
  | Some entries -> read_package b ~display ~has:(fun n -> List.mem n entries) t

(* The package in directory [dir]. *)
let read_dir ?limits ~display (dir : string) : pkg = read_tree ?limits ~display (dir_tree dir)

(* A folder whose subdirectories with a package.haus are packages; the
   others' broken ones are skipped, named by the folder's real last name.
   They count together: over what a build may read or list, reading ends. *)
let read_folder ?(limits = default_limits) (folder : string) : pkg list * skipped list =
  let rp = match real folder with Some p -> p | None -> fail_nowhere "import-not-found" ("the folder of packages " ^ Error.quote folder ^ " can't be found") in
  let last = Filename.basename rp in
  (* listed one entry at a time, stopping past the limit: a folder of a
     million entries costs no more than one of 4097 (§13.3) *)
  let entries =
    match list_dir ~limit:limits.folder_entries rp with
    | None -> fail_nowhere "import-not-found" (Error.quote last ^ " can't be listed")
    | Some l when List.length l > limits.folder_entries ->
        fail_nowhere "too-many-files" (Printf.sprintf "the folder %s has more than %d entries" (Error.quote last) limits.folder_entries)
    | Some l -> List.sort compare l
  in
  let b = new_build limits in
  let pkgs = ref [] and skipped = ref [] in
  over_nowhere (fun () ->
      List.iter
        (fun e ->
          match real (Filename.concat rp e) with
          | Some dir when is_dir dir -> (
              match listed b dir with
              | Some has when has "package.haus" -> (
                  let display = Error.quote last ^ "/" ^ Error.quote e in
                  let name = ref None in
                  match read_package b ~display ~named:(fun n -> name := Some n) ~has (dir_tree dir) with
                  | p -> pkgs := { p with by_dir = false } :: !pkgs
                  | exception Error.Haus_error err -> skipped := { sdisplay = display; sname = !name; sreason = err.message } :: !skipped)
              | _ -> ())
          | _ -> ())
        entries);
  (List.rev !pkgs, List.rev !skipped)

(* ── compiling (packages.md §3, §7) ── *)

type given = { direct : pkg list; found : pkg list; skipped : skipped list }

let no_packages = { direct = []; found = []; skipped = [] }

type source =
  | Text of string  (** a schema text: no relative imports *)
  | Entry of { file : string; root : string option }  (** an entry file, and the build's root option *)

type compiled = {
  app : Schema.file list;  (** the application's schema files, the entry first, each with its warnings *)
  entry : Schema.checked;
  reached : pkg list;  (** the packages the schema reaches, by name *)
  config : Decode.config;
  warnings : Schema.warning list;  (** those of the entry file *)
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
          (Printf.sprintf "%s, given as %s, is not the built-in official package %s: an official package can't be replaced"
             (Error.quote p.name) p.where (Error.quote o.name))
    | _ -> ());
    match Hashtbl.find_opt t p.name with
    | Some q when not (same_package p q) ->
        fail_nowhere "duplicate-package"
          (Printf.sprintf "two packages named %s: %s (%s) and %s (%s)" (Error.quote p.name) (Error.quote q.version) q.where
             (Error.quote p.version) p.where)
    | _ -> Hashtbl.replace t p.name p
  in
  List.iter add g.direct;
  (* a package given by its directory is used instead of one found in a
     folder; a package value replaces none (packages.md §2) *)
  let by_dir = Hashtbl.create 8 in
  List.iter (fun p -> if p.by_dir then Hashtbl.replace by_dir p.name ()) g.direct;
  List.iter (fun p -> if not (Hashtbl.mem by_dir p.name) then add p) g.found;
  List.iter (fun p -> if not (Hashtbl.mem t p.name) then Hashtbl.replace t p.name p) officials;
  t

(* A file of the schema while its imports are found: they are followed with a
   list of the files that wait, never on the call stack. *)
type loading = {
  number : int;
  parsed : A.file;
  prefix : string;
  package : (string * string) option;
  standard : bool;
  at : (loading * A.import * string) option;
      (** the file and the import that lead to it, and its name in messages *)
  find : loading -> A.import -> found;  (** the module that an import of the file names *)
  mutable imports : (A.import * Schema.module_) list;  (** the last first *)
  mutable complete : bool;
}

and found = Time | Known of loading | New of loading

(* An error inside a file that an import reaches is reported at the import,
   its message starting with the import and the place in that file (§13.3,
   "errors-at-import"); a long chain of imports is cut in the middle. *)
let outward at (e : Error.t) =
  match e.place with
  | Error.At (l, c) ->
      let rec go at (l, c) shown =
        match at with
        | None -> ((l, c), shown)
        | Some (x, (i : A.import), name) -> go x.at i.ipos (Printf.sprintf "%s (%d:%d): " name l c :: shown)
      in
      let (l, c), shown = go at (l, c) [] in
      let n = List.length shown in
      let shown = if n <= 8 then shown else List.filteri (fun i _ -> i < 4) shown @ ("…: " :: List.filteri (fun i _ -> i >= n - 4) shown) in
      { e with place = Error.At (l, c); message = String.concat "" shown ^ e.message }
  | Path _ | Nowhere -> e

let within at f = try f () with Error.Haus_error e -> raise (Error.Haus_error (outward at e))

(* The former official package @haus-fmt/uuid is the standard module std/uuid
   now (core §13.2). *)
let former_uuid = "@haus-fmt/uuid"

(* A name as an import spells it (grammar.ebnf, `path_name`). *)
let is_path_name n =
  let first c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '_' || c = '-' in
  n <> "" && first n.[0] && String.for_all (fun c -> first c || c = '.') n

(* The id of a file outside a package (§13.3, "Identity"): `./`, its path
   from the root without `.schema.haus` (an entry file not so named keeps
   its whole name). *)
let file_id rel = "./" ^ if Filename.check_suffix rel ".schema.haus" then Filename.chop_suffix rel ".schema.haus" else rel

(* What an entry file is, before anything is compiled. *)
type start =
  | Start_text of string
  | Start_file of { entry_real : string; root_real : string }
  | Start_package of pkg  (** a package's schema.haus given as the entry file (§13.3, "entry-package") *)

let start b (source : source) : start =
  match source with
  | Text text -> Start_text text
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
      (* the names from the root to the entry file are path names, so that
         every id has one form; checked before the file is read *)
      List.iter
        (fun n ->
          if not (is_path_name n) then
            fail_nowhere "import-not-found"
              (Printf.sprintf
                 "the entry file's path from the root has the name %s, which is no path name as an import spells it ([A-Za-z0-9_-] then [A-Za-z0-9_.-]): the file is not read"
                 (Error.quote n)))
        (segments (relative ~base:root_real entry_real));
      let package_beside =
        if Filename.basename entry_real <> "schema.haus" then None
        else match listed b entry_dir with Some has when has "package.haus" -> Some has | _ -> None
      in
      (match package_beside with
      | Some has ->
          (* named, in messages, by its path from the root's parent *)
          let display = Error.escape (relative ~base:(Filename.dirname root_real) entry_dir) in
          Start_package (read_package b ~display ~has (dir_tree entry_dir))
      | None -> Start_file { entry_real; root_real })

(* Counts the texts of the packages given to a compile, each package once. *)
let count_given b (g : given) =
  let counted : (string, pkg list) Hashtbl.t = Hashtbl.create 16 in
  let count p =
    let same q = q.manifest == p.manifest && q.schema == p.schema in
    let before = Option.value (Hashtbl.find_opt counted p.name) ~default:[] in
    if not (p.official || List.exists same before) then begin
      Hashtbl.replace counted p.name (p :: before);
      count_text b (String.length p.manifest + String.length p.schema)
    end
  in
  List.iter count g.direct;
  List.iter count g.found

let compile ?(limits = default_limits) ?(given = no_packages) ?(codecs : (string * Decode.codec) list = [])
    (source : source) : compiled =
  over_nowhere @@ fun () ->
  let b = new_build limits in
  let start = start b source in
  (match start with Start_text text -> Schema_parser.check_size text; count_text b (String.length text) | Start_file _ | Start_package _ -> ());
  count_given b given;
  (* the entry file's package is one of the schema's: a package given with
     its name is the same one or a second (duplicate-package) *)
  let given = match start with Start_package p -> { given with direct = p :: given.direct } | _ -> given in
  let reg = registry given in
  let opened = ref [] and count = ref 0 in
  let open_file ?at ?package ?(standard = false) ~prefix ~find text =
    let parsed = within at (fun () -> Schema_parser.parse text) in
    let x = { number = !count; parsed; prefix; package; standard; at; find; imports = []; complete = false } in
    incr count;
    opened := x :: !opened;
    x
  in
  (* the schema files so far, the standard modules left out, which are built
     in: asked before a file is opened for the import [i] *)
  let schema_files = ref 0 in
  let one_more_file (i : A.import option) =
    if !schema_files >= limits.schema_files then begin
      let msg = Printf.sprintf "the schema reaches more than %d schema files" limits.schema_files in
      match i with Some i -> fail_at i.ipos "too-many-files" msg | None -> fail_nowhere "too-many-files" msg
    end;
    incr schema_files
  in
  (* the file opened for a key, a package's name or a path; one still open is
     a cycle, which [cycle] reports *)
  let once table key ~cycle open_new =
    match Hashtbl.find_opt table key with
    | Some x when x.complete -> Known x
    | Some _ -> cycle ()
    | None ->
        let x = open_new () in
        Hashtbl.replace table key x;
        New x
  in
  let packages : (string, loading) Hashtbl.t = Hashtbl.create 16 in
  let modules : (string, loading) Hashtbl.t = Hashtbl.create 1 in
  let reached = ref [] in
  let standard x (i : A.import) name =
    match Schema.std_module i name with
    | `Time -> Time
    | `Uuid ->
        once modules name ~cycle:(fun () -> assert false) (fun () ->
            open_file ~at:(x, i, "std/uuid") ~standard:true ~prefix:"std/uuid" ~find:(fun _ _ -> assert false) (List.assoc "uuid" Official.std))
  in
  let rec package_named x (i : A.import) name major =
    match Hashtbl.find_opt reg name with
    | None ->
        let skipped = List.filter (fun s -> s.sname = None || s.sname = Some name) given.skipped in
        let note =
          match skipped with
          | [] when name = former_uuid -> ": it became the standard module std/uuid, so import std/uuid instead, with the same types"
          | [] -> ""
          | l -> "; skipped in the folders given: " ^ String.concat ", " (List.map (fun s -> s.sdisplay ^ " (" ^ s.sreason ^ ")") (List.filteri (fun i _ -> i < 5) l)) ^ (if List.length l > 5 then Printf.sprintf ", and %d more" (List.length l - 5) else "")
        in
        fail_at i.ipos "import-not-found" ("no package " ^ Error.quote name ^ " was given to the build" ^ note)
    | Some p -> (
        (match major with
        | Some m when m <> p.major ->
            fail_at i.ipos "import-version" (Printf.sprintf "the import asks for %s@%s, and the package given is %s %s" (Error.quote name) (Error.quote m) (Error.quote name) (Error.quote p.version))
        | _ -> ());
        let cycle () = fail_at i.ipos "import-cycle" ("the packages import each other in a cycle, through " ^ Error.quote name) in
        once packages name ~cycle (fun () ->
            if p.rules_field then
              fail_at i.ipos "package-manifest"
                (Printf.sprintf "%s (%s) has the field rules of packages.md 0.2 in its package.haus: a package's rules are written in its schema.haus, in the rule language; remove the field" (Error.quote p.name) p.where);
            if String.length p.schema > limits.schema_file then
              fail_at i.ipos "file-too-large" (Printf.sprintf "the schema of %s is larger than %d bytes" (Error.quote p.name) limits.schema_file);
            open_package ~at:(x, i, Error.quote p.name ^ "'s schema.haus") p))
  and open_package ?at p =
    one_more_file (Option.map (fun (_, i, _) -> i) at);
    let x = open_file ?at ~package:(p.name, p.major) ~prefix:(p.name ^ "@" ^ p.major) ~find:(in_package p) p.schema in
    reached := p :: !reached;
    x
  (* the imports of a package's schema: standard modules and packages; a
     relative import has no path from the root, so its message shows the
     package's name and the import as written (§13.3, "The root") *)
  and in_package p x (j : A.import) =
    match j.module_ with
    | A.Std n -> standard x j n
    | A.Package (n, m) -> package_named x j n m
    | A.Path q ->
        fail_at j.ipos "package-path"
          (Printf.sprintf "%s's schema.haus has the relative import %s: a package imports other packages by name, never files"
             (Error.quote p.name) (Error.quote q))
  in
  let open_app ?at ~prefix ~path text =
    let find x (j : A.import) =
      match j.module_ with
      | A.Std n -> standard x j n
      | A.Package (n, m) -> package_named x j n m
      | A.Path p -> path x j p
    in
    open_file ?at ~prefix ~find text
  in
  let entry =
    match start with
    | Start_text text ->
        one_more_file None;
        (* a schema text with no file name has the id ./schema (§13.3) *)
        open_app ~prefix:"./schema" text ~path:(fun _ j _ ->
            fail_at j.ipos "import-unavailable" "this schema is a text without files: only standard modules and packages can be imported")
    | Start_package p ->
        (* the package's schema, as when it is imported: the package's ids,
           no file imports, one of the schema's packages *)
        if p.rules_field then
          fail_nowhere "package-manifest"
            (Printf.sprintf "%s (%s) has the field rules of packages.md 0.2 in its package.haus: a package's rules are written in its schema.haus, in the rule language; remove the field" (Error.quote p.name) p.where);
        let x = open_package p in
        Hashtbl.replace packages p.name x;
        x
    | Start_file { entry_real; root_real } ->
        let files : (string, loading) Hashtbl.t = Hashtbl.create 16 in
        let read_schema ~display ~(at : A.import option) path =
          one_more_file at;
          let err code msg = match at with Some j -> fail_at j.ipos code msg | None -> fail_nowhere code msg in
          match read_counted b ~limit:limits.schema_file (fun ~limit -> read_regular ~expect:path ~limit path) with
          | Read t -> t
          | Too_large _ -> err "file-too-large" (Printf.sprintf "%s is larger than %d bytes: it is not read" display limits.schema_file)
          | Link -> err "import-not-found" (display ^ " is a symbolic link, which a relative import never follows")
          | Not_regular | Missing -> err "import-not-found" (display ^ " is not a regular file")
        in
        (* a path's names from the root, [] for the root itself *)
        let from_root path = match relative ~base:root_real path with "." -> [] | r -> String.split_on_char '/' r in
        let rec open_path ~prefix ?at ~display path =
          let text = read_schema ~display ~at:(Option.map (fun (_, j, _) -> j) at) path in
          open_app ?at ~prefix text ~path:(relative_import (Filename.dirname path))
        and relative_import dir x (j : A.import) (p : string) =
          try follow_import dir x j p with Over msg -> fail_at j.ipos "too-many-files" (Error.quote p ^ ": " ^ msg)
        and follow_import dir x (j : A.import) (p : string) =
          let names = String.split_on_char '/' p in
          let ups = List.length (List.filter (( = ) "..") names) in
          let down = List.filter (fun n -> n <> "." && n <> "..") names in
          (* a message about the import shows it as written, quoted, then
             the path it resolves to from the root, escaped and never cut
             (§13.3, "import-in-messages"), computed on the text *)
          let shown =
            let here = from_root dir in
            let kept = List.length here - ups in
            let base = if kept >= 0 then List.filteri (fun i _ -> i < kept) here else List.init (-kept) (fun _ -> "..") in
            let path = String.concat "/" (base @ down) ^ ".schema.haus" in
            Printf.sprintf "%s (%s)" (Error.quote p) (Error.escape path)
          in
          let not_found msg = fail_at j.ipos "import-not-found" (shown ^ ": " ^ msg) in
          (* 1. above the root, on the text *)
          let depth = List.length (segments dir) - List.length (segments root_real) in
          if ups > depth then fail_at j.ipos "import-outside-root" ("the import " ^ shown ^ " goes above the build's root");
          let base = List.fold_left (fun d _ -> Filename.dirname d) dir (List.init ups Fun.id) in
          (* 2. the walk down, each name as its directory lists it, none a link *)
          let rec walk d = function
            | [] -> d
            | [ last ] ->
                let fname = last ^ ".schema.haus" in
                (match listed b d with
                | None -> not_found "a directory on its path can't be listed"
                | Some has -> if not (has fname) then not_found "its directory lists no such file");
                let f = Filename.concat d fname in
                if is_link f then not_found "the file is a symbolic link, which a relative import never follows";
                f
            | n :: rest ->
                (match listed b d with
                | None -> not_found "a directory on its path can't be listed"
                | Some has -> if not (has n) then not_found ("no directory " ^ Error.quote n));
                let sub = Filename.concat d n in
                if is_link sub then not_found (Error.quote n ^ " is a symbolic link, which a relative import never follows");
                if not (is_dir sub) then not_found (Error.quote n ^ " is no directory");
                walk sub rest
          in
          let target = walk base down in
          (* 3. a target in a package's directory: from its directory up to the root *)
          let rec up d =
            (match listed b d with
            | None -> not_found "whether it is in a package's directory can't be checked"
            | Some has ->
                if has "package.haus" then
                  fail_at j.ipos "package-path"
                    (Printf.sprintf "%s is in a package's directory (%s): import the package by name" shown
                       (Error.escape (match from_root d with [] -> "the root" | ns -> String.concat "/" ns))));
            if List.length (segments d) > List.length (segments root_real) then up (Filename.dirname d)
          in
          up (Filename.dirname target);
          (* 4. the file *)
          once files target
            ~cycle:(fun () -> fail_at j.ipos "import-cycle" ("the schema files import each other in a cycle, through " ^ shown))
            (fun () -> open_path ~prefix:(file_id (relative ~base:root_real target)) ~at:(x, j, Error.quote p) ~display:shown target)
        in
        let rel = relative ~base:root_real entry_real in
        let x = open_path ~prefix:(file_id rel) ~display:(Error.escape rel) entry_real in
        Hashtbl.replace files entry_real x;
        x
  in
  let rec find_imports = function
    | [] -> ()
    | (x, []) :: waiting ->
        x.complete <- true;
        find_imports waiting
    | (x, i :: rest) :: waiting -> (
        let add m = x.imports <- (i, m) :: x.imports in
        match within x.at (fun () -> x.find x i) with
        | Time -> add Schema.Std_time; find_imports ((x, rest) :: waiting)
        | Known y -> add (File y.number); find_imports ((x, rest) :: waiting)
        | New y -> add (File y.number); find_imports ((y, y.parsed.imports) :: (x, rest) :: waiting))
  in
  find_imports [ (entry, entry.parsed.imports) ];
  let source x : Schema.source =
    { parsed = x.parsed; prefix = x.prefix; package = x.package; standard = x.standard; imports = List.rev x.imports; in_file = within x.at }
  in
  let entry = Schema.compile (Array.of_list (List.rev_map source !opened)) in
  let config =
    if codecs = [] then Decode.no_config
    else begin
      let by_id = Hashtbl.create 8 in
      List.iter (fun (id, c) -> if not (Hashtbl.mem by_id id) then Hashtbl.replace by_id id c) codecs;
      Decode.config (Hashtbl.find_opt by_id)
    end
  in
  {
    app = List.filteri (fun i (f : Schema.file) -> i = 0 || f.file_package = None) entry.files;
    entry;
    reached = List.sort (fun (a : pkg) (b : pkg) -> compare a.name b.name) !reached;
    config;
    warnings = entry.warnings;
  }

let find (c : compiled) name = Schema.find c.entry name
