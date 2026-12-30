(* Compiling a schema (spec §14): from its parsed files, each with the files
   its imports lead to, to the types they define ([Types]) with their rules,
   the warnings of each file, and what the schema costs to load. *)

module A = Schema_ast
module Tbl = Ptbl

let fail (l, c) code msg = Error.raise_at code l c msg
let quote = Error.quote

type warning = { wcode : string; wline : int; wcol : int; wmessage : string }

(* ── files ── *)

(* What an import leads to: std/time, whose types are built in, or the file
   with a number, which comes after the one that imports it. *)
type module_ = Std_time | File of int

type source = {
  parsed : A.file;
  prefix : string;  (** the first part of its types' ids: ./schema, @acme/x@1, std/uuid *)
  package : (string * string) option;  (** the package's name and major version *)
  standard : bool;
  imports : (A.import * module_) list;
  in_file : (unit -> unit) -> unit;
      (** runs a check of the file, whose errors it reports at the import that
          leads to it (§13.3, "errors-at-import") *)
}

type file = {
  id : string;
  file_package : (string * string) option;
  defs : (string * Types.def) list;  (** its definitions, in order *)
  imported : (string * Types.def) list;  (** the types its imports name *)
  warnings : warning list;
}

type checked = {
  files : file list;  (** the entry file first, without the standard modules *)
  defs : (string * Types.def) list;  (** those of the entry file, and so on *)
  imports : (string * Types.def) list;
  warnings : warning list;
  warnings_left_out : int;  (** how many more there are than the 200 that are kept, in all files *)
  cost : Load_cost.t;
  compile_report : unit -> string list;  (** what the schema costs to load, for tests: the lines of test-suite/rules/formats.md, Appendix B *)
  rules : (string * Rule_load.tag Rule_eval.rule) list;  (** those of the entry file, by type name *)
}

(* ── std/time ── *)

(* std/time's types are built in (§15): each decodes its own tag around one
   string, which the type's rule in the module's schema checks, as
   [invalid-time] at the string. They are made below, from the module's
   text. *)
type std_time = (string, Types.builtin * Types.def) Tbl.t

(* ── scopes ── *)

(* The names of each file: those its imports name, and its definitions. *)
let scopes (std_time : std_time) (sources : source array) =
  let exports = Array.make (Array.length sources) (Tbl.create 0) in
  let own u =
    if Tbl.length exports.(u) = 0 then begin
      let t = Tbl.create 16 in
      List.iteri (fun place (d : A.def) -> if not (Tbl.mem t d.name) then Tbl.replace t d.name (Graph.Def { unit_ = u; place })) sources.(u).parsed.defs;
      exports.(u) <- t
    end;
    exports.(u)
  in
  (* a message shows a few of the module's types, never its whole list *)
  let unknown p n names =
    let shown = List.sort compare names |> List.filteri (fun i _ -> i < 5) |> List.map quote |> String.concat ", " in
    let more = List.length names - 5 in
    fail p "unknown-import"
      (Printf.sprintf "the module has no type %s (it has: %s%s)" (quote n) shown (if more > 0 then Printf.sprintf ", and %d more" more else ""))
  in
  let scope u (s : source) =
    let scope = Tbl.create 16 in
    List.iter
      (fun ((i : A.import), module_) ->
        List.iter
          (fun (n, p) ->
            if Tbl.mem scope n then fail p "duplicate-import" ("the type " ^ quote n ^ " is imported twice");
            let target =
              match module_ with
              | Std_time -> (
                  match Tbl.find_opt std_time n with
                  | Some (b, _) -> Graph.Time b
                  | None -> unknown p n (Tbl.fold (fun k _ l -> k :: l) std_time []))
              | File v -> ( match Tbl.find_opt (own v) n with Some t -> t | None -> unknown p n (Tbl.fold (fun k _ l -> k :: l) (own v) []))
            in
            Tbl.replace scope n target)
          i.names)
      s.imports;
    List.iteri
      (fun place (d : A.def) ->
        if Graph.is_prelude d.name && not s.standard then fail d.typos "redefine-prelude" (d.name ^ " is a prelude type, which schemas can't redefine");
        if Tbl.mem scope d.name then fail d.typos "duplicate-type" ("the type " ^ quote d.name ^ " is defined twice, or imported and defined");
        let seen = Tbl.create 4 in
        List.iter
          (fun (p, pos) ->
            if p.[0] = '_' then fail pos "invalid-parameter" ("a type parameter starts with '_': " ^ quote p);
            if Tbl.mem seen p then fail pos "invalid-parameter" ("the parameter " ^ quote p ^ " twice");
            Tbl.replace seen p ())
          d.params;
        Tbl.replace scope d.name (Graph.Def { unit_ = u; place }))
      s.parsed.defs;
    scope
  in
  Array.mapi
    (fun u s ->
      let result = ref (Tbl.create 0) in
      s.in_file (fun () -> result := scope u s);
      !result)
    sources

(* ── warnings ── *)

let max_warnings = 200

(* The warnings that a graph gives beside those found while it was read:
   spreads that drop a rule, cases without a schema-based JSON form, and
   types without a value. *)
let later_warnings cost (g : Graph.t) (r : Instances.result) notice =
  let add d pos code message =
    let x = g.defs.(d) in
    if not x.info.standard then notice { Graph.unit_ = x.in_unit; pos; code; message }
  in
  Array.iter
    (fun (n : Graph.node) ->
      let member = function
        | Graph.Spread s ->
            let e = g.defs.(g.nodes.(g.ends.(g.defs.(s.def).root).node).def) in
            if e.src.rule <> None then
              add n.def s.pos "spread-drops-rule" (fun () ->
                  Printf.sprintf "a spread copies the tags of %s, not its rule: to keep it, use the type in a payload" (quote g.defs.(s.def).info.name))
        | Case { args = [ a ]; pos; tag; _ } when Graph.is_record g a && g.shapes.(g.ends.(a).node).reserved ->
            add n.def pos "no-json-form" (fun () -> "the case " ^ quote tag.text ^ " has a field _tag or _args: no schema-based JSON form")
        | _ -> ()
      in
      match n.kind with
      | Record (_, ms) | Variant (_, ms) ->
          Load_cost.at cost n.def g.defs.(n.def).src.typos;
          Load_cost.step cost (List.length ms);
          List.iter member ms
      | _ -> ())
    g.nodes;
  List.iter
    (fun (d : Types.def) ->
      add d.number g.defs.(d.number).src.npos "uninhabited-type" (fun () ->
          quote d.name ^ " has no value: each would hold another one, without end"))
    (Instances.uninhabited cost r)

(* The first [max_warnings], file by file and in source order, with their
   messages, and how many more there are. *)
let keep_warnings (notices : Graph.notice list) =
  let order (a : Graph.notice) (b : Graph.notice) = compare (a.unit_, a.pos) (b.unit_, b.pos) in
  let sorted = List.stable_sort order (List.rev notices) in
  let kept = List.filteri (fun i _ -> i < max_warnings) sorted in
  ( List.map (fun (n : Graph.notice) -> (n.unit_, { wcode = n.code; wline = fst n.pos; wcol = snd n.pos; wmessage = n.message () })) kept,
    List.length sorted - List.length kept )

(* ── the compile report (test-suite/rules/formats.md, Appendix B) ── *)

(* The place of an argument, from the value. *)
let argument_path (c : Rule_load.clause_cost) (n : Rule_load.bound) =
  let rec up inside acc = if inside = 0 then acc else let (b : Rule_load.nest) = c.nests.(inside - 1) in up b.inside (b.at :: acc) in
  "$" ^ String.concat "" (List.map (Printf.sprintf "[%d]") (up n.inside [ n.at ]))

let report_lines (g : Graph.t) (cost : Load_cost.t) (rules : (Rule_load.file_rules * (Rule_load.clause_cost * int array) list list) list) =
  let operations = Array.make (Array.length g.defs) 0 in
  let use id k (u : Rule_load.use) =
    Printf.sprintf "use %s %d %d %d %d %d" id k u.counted.nodes u.counted.positions u.counted.runs u.width
  in
  let of_type (t : Rule_load.type_cost) clauses =
    let id = t.of_def.id in
    let argument (c : Rule_load.clause_cost) sums i (n : Rule_load.bound) =
      if sums.(i) = 0 then None
      else
        Some
          (match c.tag with
          | None -> Printf.sprintf "argument %s - - %d" id sums.(i)
          | Some tag -> Printf.sprintf "argument %s %s %s %d" id tag (argument_path c n) sums.(i))
    in
    List.iter
      (fun ((c : Rule_load.clause_cost), _) -> operations.(t.of_def.number) <- max operations.(t.of_def.number) c.operations)
      clauses;
    List.concat_map (fun ((c : Rule_load.clause_cost), sums) -> List.filter_map Fun.id (Array.to_list (Array.mapi (argument c sums) c.names))) clauses
    @ List.mapi (use id) (List.concat_map (fun ((c : Rule_load.clause_cost), _) -> c.clause_uses) clauses)
  in
  let of_file u ((f : Rule_load.file_rules), sums) =
    if g.units.(u).standard then []
    else
      List.concat_map Fun.id (List.map2 of_type f.types sums)
      @ List.map (fun (name, x) -> use (g.units.(u).prefix ^ "#" ^ name) 0 x) f.patterns
  in
  let rule_lines = List.concat (List.mapi of_file rules) in
  let type_line (d : Graph.def) =
    if d.info.standard then None
    else Some (Printf.sprintf "type %s %d %d" d.info.id g.entries.(d.info.number) operations.(d.info.number))
  in
  (Printf.sprintf "cost %d %d %d" (Load_cost.total cost) cost.entries cost.pairs :: List.filter_map type_line (Array.to_list g.defs)) @ rule_lines
  |> List.sort String.compare

(* ── compiling ── *)

(* The files of a schema, the entry first, each before those it imports. *)
let compile_with (std_time : std_time) (sources : source array) : checked =
  let scopes = scopes std_time sources in
  let units =
    Array.mapi
      (fun u (s : source) -> { Graph.file = s.parsed; prefix = s.prefix; package = s.package; standard = s.standard; scope = scopes.(u) })
      sources
  in
  let notices = ref [] in
  let notice n = notices := n :: !notices in
  let cost = Load_cost.create (Array.fold_left (fun n (s : source) -> n + s.parsed.bytes) 0 sources) in
  let unit_of d =
    let rec go u d = let n = List.length sources.(u).parsed.defs in if d < n then u else go (u + 1) (d - n) in
    go 0 d
  in
  let rejected def error =
    sources.(unit_of def).in_file (fun () -> raise (Error.Haus_error error));
    raise (Error.Haus_error error)
  in
  (* a part of the loading that goes through the types of all files *)
  let of_types go =
    try go () with
    | Graph.Rejected { def; error } -> rejected def error
    | Load_cost.Too_many_steps ->
        rejected cost.def { code = "step-budget"; message = Load_cost.too_many_steps; place = Error.At (fst cost.pos, snd cost.pos) }
  in
  let g, types =
    of_types (fun () ->
        let g = Graph.make ~notice cost units in
        (g, Instances.make g cost))
  in
  let of_unit = Array.make (Array.length units) [] in
  for d = Array.length g.defs - 1 downto 0 do
    let x = g.defs.(d) in
    of_unit.(x.in_unit) <- (x.src, x.info) :: of_unit.(x.in_unit)
  done;
  let rules =
    Array.mapi
      (fun u (s : source) ->
        let result = ref Rule_load.no_rules in
        (* a standard module's cost doesn't count (§14) *)
        s.in_file (fun () -> result := Rule_load.load ~cost:(if s.standard then Load_cost.create s.parsed.bytes else cost) ~entries:g.entries of_unit.(u) s.parsed.tops);
        !result)
      sources
  in
  let sums =
    Rule_load.sum_steps cost (List.map2 (fun (r : Rule_load.file_rules) (s : source) -> (r.types, s.in_file)) (Array.to_list rules) (Array.to_list sources))
  in
  of_types (fun () -> later_warnings cost g types notice);
  let warnings, warnings_left_out = keep_warnings !notices in
  let by_place = Array.map Array.of_list of_unit in
  let file u (s : source) =
    let imported =
      List.concat_map
        (fun ((i : A.import), _) ->
          List.filter_map
            (fun (n, _) ->
              match Tbl.find_opt scopes.(u) n with
              | Some (Graph.Def { unit_; place }) -> Some (n, snd by_place.(unit_).(place))
              | Some (Time _) -> Option.map (fun (_, d) -> (n, d)) (Tbl.find_opt std_time n)
              | None -> None)
            i.names)
        s.imports
    in
    {
      id = s.prefix;
      file_package = s.package;
      defs = List.map (fun ((a : A.def), d) -> (a.name, d)) of_unit.(u);
      imported;
      warnings = List.filter_map (fun (v, w) -> if v = u then Some w else None) warnings;
    }
  in
  let files = Array.to_list (Array.mapi file sources) in
  let entry = List.hd files in
  {
    files = List.filteri (fun u _ -> not sources.(u).standard) files;
    defs = entry.defs;
    imports = entry.imported;
    warnings = entry.warnings;
    warnings_left_out;
    cost;
    compile_report = (fun () -> report_lines g cost (List.combine (Array.to_list rules) sums));
    rules = rules.(0).compiled;
  }

(* ── the standard modules (core §13.2) ── *)

let plain_source ?(standard = false) ~prefix parsed =
  { parsed; prefix; package = None; standard; imports = []; in_file = (fun f -> f ()) }

let std_file name = Schema_parser.parse (List.assoc name Official.std)

let std_time : std_time =
  let c = compile_with (Tbl.create 0) [| plain_source ~standard:true ~prefix:"std/time" (std_file "time") |] in
  let t = Tbl.create 8 in
  List.iter (fun (n, (d : Types.def)) -> Tbl.replace t n (Types.BTime (n, Option.value d.rule ~default:(fun _ -> (None, 0))), d)) c.defs;
  t

let compile = compile_with std_time

(* std/uuid is a file of the schema that imports it, one that doesn't count
   in its cost. *)
let std_uuid = std_file "uuid"
let std_uuid_defs = (compile [| plain_source ~standard:true ~prefix:"std/uuid" std_uuid |]).defs

(* The types of both standard modules. *)
let std_defs = Tbl.fold (fun name (_, d) l -> (name, d) :: l) std_time std_uuid_defs

(* What an import of a standard module leads to. *)
let std_module (i : A.import) name =
  match name with
  | "time" -> `Time
  | "uuid" -> `Uuid
  | "money" -> fail i.ipos "unknown-module" "std/money is no standard module any more: import @haus-fmt/money (Money) instead"
  | _ -> fail i.ipos "unknown-module" ("no standard module std/" ^ quote name ^ ": the standard modules are std/time and std/uuid")

(* A parsed file on its own, which may import standard modules only. *)
let check ?(prefix = "./schema") (parsed : A.file) =
  let uuid = ref false in
  let imports =
    List.map
      (fun (i : A.import) ->
        match i.module_ with
        | A.Std n -> (
            match std_module i n with
            | `Time -> (i, Std_time)
            | `Uuid ->
                uuid := true;
                (i, File 1))
        | _ -> fail i.ipos "import-unavailable" "this schema is read without a module resolver: only standard modules can be imported")
      parsed.imports
  in
  let entry = { (plain_source ~prefix parsed) with imports } in
  compile (if !uuid then [| entry; plain_source ~standard:true ~prefix:"std/uuid" std_uuid |] else [| entry |])

(* A schema text with no file name has the id ./schema (§13.3, "text-schema"). *)
let check_text ?prefix text = check ?prefix (Schema_parser.parse text)
let find (c : checked) name = List.assoc_opt name c.defs

(* ── a batch runner's view of a file (test-suite/rules/formats.md, Appendix A) ── *)

(* The definitions, by place, that name a type or parameter the file doesn't
   define, directly or through the types they name. *)
let reach_undefined (defs : A.def array) first =
  let users = Array.make (Array.length defs) [] and undefined = Array.make (Array.length defs) false in
  let todo = ref [] in
  let mark d = if not undefined.(d) then (undefined.(d) <- true; todo := d :: !todo) in
  let rec look d (t : A.ty) =
    match t with
    | A.Name (n, _, args) -> name d n; List.iter (look d) args
    | Param (n, _) -> if not (List.mem_assoc n defs.(d).params) then mark d
    | Record r -> List.iter (function A.Field f -> look d f.fty | FSpread s -> name d s.sname) r.members
    | Variant v -> List.iter (function A.Case c -> List.iter (look d) c.args | VSpread s -> name d s.sname) v.alts
  and name d n =
    match Tbl.find_opt first n with
    | Some e -> users.(e) <- d :: users.(e)
    | None -> if not (Graph.is_prelude n) then mark d
  in
  Array.iteri (fun d (x : A.def) -> look d x.body) defs;
  while !todo <> [] do
    let d = List.hd !todo in
    todo := List.tl !todo;
    List.iter mark users.(d)
  done;
  undefined

(* The rules of a file on their own: imports are left out, and a type that
   breaks a rule of core §14 is taken for Any. *)
let rules_of_file (parsed : A.file) =
  let defs = Array.of_list parsed.defs in
  let first = Tbl.create 16 and again = Array.make (Array.length defs) false in
  Array.iteri (fun d (x : A.def) -> if Tbl.mem first x.name then again.(d) <- true else Tbl.replace first x.name d) defs;
  let undefined = reach_undefined defs first in
  let any = Array.map2 ( || ) undefined again in
  let scope = Tbl.create 16 in
  Tbl.iter (fun n place -> Tbl.replace scope n (Graph.Def { unit_ = 0; place })) first;
  let units = [| { Graph.file = parsed; prefix = "./schema"; package = None; standard = false; scope } |] in
  let rec types () =
    let cost = Load_cost.create parsed.bytes in
    match
      let g = Graph.make ~any:(Array.get any) ~closed_empty:true ~notice:ignore cost units in
      ignore (Instances.make g cost);
      g
    with
    | g -> (g, cost)
    | exception Graph.Rejected { def; error } ->
        if any.(def) || error.code = "schema-too-large" then raise (Error.Haus_error error);
        any.(def) <- true;
        types ()
  in
  let g, cost = types () in
  let places = Tbl.create 16 in
  Array.iteri (fun d (x : A.def) -> Tbl.replace places x.seq d) defs;
  let place (a : A.def) =
    let d = Option.get (Tbl.find_opt places a.seq) in
    if again.(d) then fail a.typos "rule-invalid" ("the type " ^ quote a.name ^ " is defined twice");
    if undefined.(d) && a.rule <> None then fail a.typos "rule-invalid" (quote a.name ^ " names a type that this file doesn't define")
  in
  let rules = Rule_load.load ~cost ~entries:g.entries ~place (Array.to_list (Array.map (fun (x : Graph.def) -> (x.src, x.info)) g.defs)) parsed.tops in
  ignore (Rule_load.sum_steps cost [ (rules.types, fun f -> f ()) ]);
  rules.compiled
