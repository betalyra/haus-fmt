(* The schema checker (spec §13, §14): from a parsed schema file and the
   modules its imports reach to checked definitions ([Types]), with every
   error of §14 and the warnings of a schema file. *)

open Types
module A = Schema_ast

type entry = EBuiltin of builtin * int | EDef of def
type exports = (string, def) Hashtbl.t

type warning = { wcode : string; wline : int; wcol : int; wmessage : string }

type checked = {
  defs : (string * def) list;  (** this file's definitions, in order *)
  warnings : warning list;
  rules : Rule_load.file_rules;  (** the rules of its types, by type name (also set on the types) *)
}

let fail (l, c) code msg = Error.raise_at code l c msg

(* ── the prelude ── *)

let int_kind name lo hi = BInt { iname = name; lo = Some lo; hi = Some hi }

let builtins =
  [
    ("String", (BString, 0));
    ("Bytes", (BBytes, 0));
    ("Int", (BInt { iname = "Int"; lo = None; hi = None }, 0));
    ("Int8", (int_kind "Int8" "-128" "127", 0));
    ("Int16", (int_kind "Int16" "-32768" "32767", 0));
    ("Int32", (int_kind "Int32" "-2147483648" "2147483647", 0));
    ("Int64", (int_kind "Int64" "-9223372036854775808" "9223372036854775807", 0));
    ("UInt8", (int_kind "UInt8" "0" "255", 0));
    ("UInt16", (int_kind "UInt16" "0" "65535", 0));
    ("UInt32", (int_kind "UInt32" "0" "4294967295", 0));
    ("UInt64", (int_kind "UInt64" "0" "18446744073709551615", 0));
    ("Float32", (BFloat32, 0));
    ("Float64", (BFloat64, 0));
    ("Decimal", (BDecimal, 0));
    ("Any", (BAny, 0));
    ("Array", (BArray, 1));
    ("Map", (BMap, 1));
    ("Secret", (BSecret, 1));
    ("Stream", (BStream, 1));
  ]

let case ?(args = []) tag = RCase { tag; cdep = false; cargs = args; tpos = (0, 0); record_case = false }

let prelude_def name arity alts =
  make_def ~prelude:true ("prelude#" ^ name) name arity (Var { vclosed = true; alts })

let bool_def = prelude_def "Bool" 0 [ case "False"; case "True" ]
let maybe_def = prelude_def "Maybe" 1 [ case "None"; case ~args:[ Par 0 ] "Some" ]
let result_def = prelude_def "Result" 2 [ case ~args:[ Par 0 ] "Err"; case ~args:[ Par 1 ] "Ok" ]
let prelude_defs = [ bool_def; maybe_def; result_def ]

let prelude_names = List.map fst builtins @ List.map (fun d -> d.dname) prelude_defs
let is_prelude n = List.mem n prelude_names

let prelude_lookup n =
  match List.assoc_opt n builtins with
  | Some (b, a) -> Some (EBuiltin (b, a))
  | None -> Option.map (fun d -> EDef d) (List.find_opt (fun d -> d.dname = n) prelude_defs)

(* ── attributes ── *)

let check_attrs warn (attrs : A.attr list) =
  let seen = ref false in
  List.iter
    (fun (a : A.attr) ->
      if a.aname = "deprecated" then begin
        if !seen then fail a.apos "attribute-twice" "@deprecated twice";
        seen := true;
        match a.args with
        | None | Some [ Value.String _ ] -> ()
        | Some _ -> fail a.apos "attribute-arguments" "@deprecated takes nothing, or one string"
      end
      else warn a.apos "unknown-attribute" ("an attribute this version of haus doesn't define: @" ^ a.aname))
    attrs;
  !seen

(* ── checking a file ── *)

let opaque = { ce = Builtin (BAny, []); cenv = empty_env }

(* A type that decodes nothing: what the lenient check puts where a type
   can't be resolved. *)
let poison = Var { vclosed = true; alts = [] }

let check ?(package : (string * string) option) ?(lenient = false) ~(id_prefix : string)
    ~(resolve : A.import -> exports) (file : A.file) : checked =
  (* [lenient] (a rules batch runner, rules.md Appendix A): the errors of §14
     are not reported; what they break decodes nothing *)
  let fail p code msg = if lenient then raise Exit else fail p code msg in
  let soft f = if lenient then (try f () with Exit | Error.Haus_error _ -> ()) else f () in
  let warnings = ref [] in
  let warn (l, c) code msg = warnings := { wcode = code; wline = l; wcol = c; wmessage = msg } :: !warnings in
  let scope : (string, entry) Hashtbl.t = Hashtbl.create 16 in
  let imported = Hashtbl.create 8 in
  (* imports *)
  if not lenient then
  List.iter
    (fun (i : A.import) ->
      let ex = resolve i in
      List.iter
        (fun (n, p) ->
          if Hashtbl.mem imported n then fail p "duplicate-import" ("the type " ^ n ^ " is imported twice");
          match Hashtbl.find_opt ex n with
          | None ->
              let have = Hashtbl.fold (fun k _ acc -> k :: acc) ex [] |> List.sort compare in
              fail p "unknown-import" (Printf.sprintf "the module has no type %s (it has: %s)" n (String.concat ", " have))
          | Some d ->
              Hashtbl.replace imported n ();
              Hashtbl.replace scope n (EDef d))
        i.names)
    file.imports;
  (* definitions: names, parameters, attributes *)
  let locals =
    List.map
      (fun (d : A.def) ->
        soft (fun () ->
            if is_prelude d.name then fail d.typos "redefine-prelude" (d.name ^ " is a prelude type, which schemas can't redefine");
            if Hashtbl.mem scope d.name then fail d.typos "duplicate-type" ("the type " ^ d.name ^ " is defined twice, or imported and defined");
            let seen = Hashtbl.create 4 in
            List.iter
              (fun (p, pp) ->
                if p.[0] = '_' then fail pp "invalid-parameter" ("a type parameter starts with '_': " ^ p);
                if Hashtbl.mem seen p then fail pp "invalid-parameter" ("the parameter " ^ p ^ " twice");
                Hashtbl.replace seen p ())
              d.params);
        let is_stream = match d.body with A.Name ("Stream", _, [ _ ]) -> true | _ -> false in
        let def = make_def ?package ~is_stream (id_prefix ^ "#" ^ d.name) d.name (List.length d.params) (Builtin (BAny, [])) in
        def.paren <- d.paren;
        if not (Hashtbl.mem scope d.name) then Hashtbl.replace scope d.name (EDef def);
        (d, def))
      file.defs
  in
  let lookup n = match Hashtbl.find_opt scope n with Some e -> Some e | None -> prelude_lookup n in
  let check_attrs warn attrs = if lenient then (try check_attrs warn attrs with Error.Haus_error _ -> false) else check_attrs warn attrs in
  List.iter (fun ((d : A.def), def) -> def.deprecated <- check_attrs warn d.dattrs) locals;
  (* bodies *)
  let rec conv params ~top (t : A.ty) : rexpr =
    if lenient then (try conv' params ~top t with Exit -> poison) else conv' params ~top t
  and conv' params ~top (t : A.ty) : rexpr =
    match t with
    | A.Name (n, p, args) -> (
        match lookup n with
        | None -> fail p "unknown-type" ("unknown type " ^ n)
        | Some (EBuiltin (b, ar)) ->
            if List.length args <> ar then
              fail p "wrong-arity" (Printf.sprintf "%s takes %d argument%s, not %d" n ar (if ar = 1 then "" else "s") (List.length args));
            if b = BStream && not top then fail p "misplaced-stream" "Stream is only the whole type of a definition";
            Builtin (b, List.map (conv params ~top:false) args)
        | Some (EDef d) ->
            if List.length args <> d.arity then
              fail p "wrong-arity" (Printf.sprintf "%s takes %d argument%s, not %d" n d.arity (if d.arity = 1 then "" else "s") (List.length args));
            if d.is_stream then fail p "misplaced-stream" (n ^ " is a Stream: a stream is a whole file");
            if d.deprecated then warn p "deprecated" (n ^ " is deprecated");
            Ref (d, List.map (conv params ~top:false) args))
    | A.Param (n, p) -> (
        let rec index i = function [] -> None | (x, _) :: r -> if x = n then Some i else index (i + 1) r in
        match index 0 params with
        | Some i -> Par i
        | None -> fail p "unknown-parameter" ("unknown parameter " ^ n ^ ": declare it after the type's name"))
    | A.Record r ->
        Rec
          {
            rclosed = r.rclosed;
            members =
              List.map
                (function
                  | A.Field f ->
                      let dep = check_attrs warn f.fattrs in
                      RField { key = f.key; opt = f.optional; fdep = dep; fty = conv params ~top:false f.fty; kpos = f.kpos }
                  | A.FSpread s -> RSpread (spread_target s, s.spos))
                r.members;
          }
    | A.Variant v ->
        if v.vclosed && v.alts = [] && not lenient then fail v.vpos "closed-empty-variant" "closed < > accepts nothing";
        Var
          {
            vclosed = v.vclosed;
            alts =
              List.map
                (function
                  | A.Case c ->
                      let dep = check_attrs warn c.cattrs in
                      RCase { tag = c.tag; cdep = dep; cargs = List.map (conv params ~top:false) c.args; tpos = c.tpos; record_case = false }
                  | A.VSpread s -> RVSpread (spread_target s, s.spos))
                v.alts;
          }
  and spread_target (s : A.spread) =
    if lenient then (try spread_target' s with Exit -> make_def "lenient#poison" s.sname 0 poison) else spread_target' s
  and spread_target' (s : A.spread) =
    match lookup s.sname with
    | None -> fail s.spos "unknown-type" ("unknown type " ^ s.sname)
    | Some (EBuiltin _) -> fail s.spos "invalid-spread" (s.sname ^ " is a prelude type, which can't be spread")
    | Some (EDef d) ->
        if d.prelude then fail s.spos "invalid-spread" (s.sname ^ " is a prelude or standard type, which can't be spread");
        if d.arity > 0 then fail s.spos "invalid-spread" (s.sname ^ " has parameters: only a type without parameters can be spread");
        if d.is_stream then fail s.spos "invalid-spread" (s.sname ^ " is a Stream, which can't be spread");
        if d.deprecated then warn s.spos "deprecated" (s.sname ^ " is deprecated");
        d
  in
  List.iter (fun ((d : A.def), def) -> def.body <- conv d.params ~top:true d.body) locals;
  let local_defs = List.map snd locals in
  let is_local d = List.memq d local_defs in
  let typos d = (fst (List.find (fun (_, x) -> x == d) locals)).A.typos in
  (* unguarded recursion (spec §9.9): which parameters each definition uses
     unguarded, then the definitions it reaches unguarded *)
  let unguarded_params = Hashtbl.create 16 in
  let get_up d = match Hashtbl.find_opt unguarded_params d.id with Some l -> l | None -> [] in
  let rec ug_walk (e : rexpr) (on_par : int -> unit) (on_ref : def -> unit) =
    match e with
    | Par i -> on_par i
    | Builtin ((BSecret | BStream), args) -> List.iter (fun a -> ug_walk a on_par on_ref) args
    | Builtin _ | Rec _ | Var _ -> ()
    | Ref (d, args) ->
        on_ref d;
        let up = get_up d in
        List.iteri (fun i a -> if List.mem i up then ug_walk a on_par on_ref) args
  in
  let changed = ref true in
  while !changed do
    changed := false;
    List.iter
      (fun d ->
        let acc = ref (get_up d) in
        ug_walk d.body (fun i -> if not (List.mem i !acc) then (acc := i :: !acc; changed := true)) (fun _ -> ());
        Hashtbl.replace unguarded_params d.id !acc)
      local_defs
  done;
  let ug_edges d =
    let out = ref [] in
    ug_walk d.body (fun _ -> ()) (fun t -> if is_local t then out := t :: !out);
    !out
  in
  let reaches edges src dst =
    let seen = Hashtbl.create 16 in
    let rec go d = List.exists (fun t -> t == dst || ((not (Hashtbl.mem seen t.id)) && (Hashtbl.replace seen t.id (); go t))) (edges d) in
    go src
  in
  List.iter
    (fun d ->
      if reaches ug_edges d d then
        if lenient then d.body <- poison
        else fail (typos d) "unguarded-recursion" (d.dname ^ " refers to itself without a record field, array element or variant payload in between"))
    local_defs;
  (* growing recursion (spec §9.10): an expanding edge on a cycle of the
     parameter graph *)
  let pedges = ref [] in
  let rec params_in (e : rexpr) =
    match e with
    | Par i -> [ i ]
    | Builtin (_, args) | Ref (_, args) -> List.concat_map params_in args
    | Rec r -> List.concat_map (function RField f -> params_in f.fty | RSpread _ -> []) r.members
    | Var v -> List.concat_map (function RCase c -> List.concat_map params_in c.cargs | RVSpread _ -> []) v.alts
  in
  let rec collect d (e : rexpr) =
    match e with
    | Par _ -> ()
    | Builtin (_, args) -> List.iter (collect d) args
    | Ref (t, args) ->
        List.iter (collect d) args;
        if is_local t then
          List.iteri
            (fun j a ->
              List.iter (fun i -> pedges := ((d, i), (t, j), a <> Par i) :: !pedges) (params_in a))
            args
    | Rec r -> List.iter (function RField f -> collect d f.fty | RSpread _ -> ()) r.members
    | Var v -> List.iter (function RCase c -> List.iter (collect d) c.cargs | RVSpread _ -> ()) v.alts
  in
  List.iter (fun d -> collect d d.body) local_defs;
  let pnext (d, i) = List.filter_map (fun ((s, k), t, _) -> if s == d && k = i then Some t else None) !pedges in
  let preaches src (dd, di) =
    let seen = Hashtbl.create 16 in
    let rec go n =
      let (nd, ni) = n in
      if nd == dd && ni = di then true
      else if Hashtbl.mem seen (nd.id, ni) then false
      else (Hashtbl.replace seen (nd.id, ni) (); List.exists go (pnext n))
    in
    go src
  in
  if not lenient then
  List.iter
    (fun (s, t, expanding) ->
      if expanding && preaches t s then
        fail (typos (fst s)) "growing-recursion"
          ((fst s).dname ^ " passes a parameter, inside a bigger type, along a cycle back to itself"))
    (List.rev !pedges);
  (* spreads: cycles, then kinds *)
  let rec spreads_in (e : rexpr) =
    match e with
    | Par _ -> []
    | Builtin (_, args) | Ref (_, args) -> List.concat_map spreads_in args
    | Rec r -> List.concat_map (function RField f -> spreads_in f.fty | RSpread (d, p) -> [ (d, p, `Rec) ]) r.members
    | Var v ->
        List.concat_map (function RCase c -> List.concat_map spreads_in c.cargs | RVSpread (d, p) -> [ (d, p, `Var) ]) v.alts
  in
  let through_of t = let _, _, th = whnf t.body empty_env in t :: th in
  let sp_edges d = List.concat_map (fun (t, _, _) -> through_of t) (spreads_in d.body) |> List.filter is_local in
  List.iter
    (fun d ->
      if reaches sp_edges d d then if lenient then d.body <- poison else fail (typos d) "spread-cycle" (d.dname ^ " spreads itself"))
    local_defs;
  if not lenient then
  List.iter
    (fun d ->
      List.iter
        (fun (t, p, kind) ->
          match (whnf t.body empty_env, kind) with
          | (Rec _, _, _), `Rec | (Var _, _, _), `Var -> ()
          | _, `Rec -> fail p "invalid-spread" (t.dname ^ " is no record, so it can't be spread into a record")
          | _, `Var -> fail p "invalid-spread" (t.dname ^ " is no variant, so it can't be spread into a variant"))
        (spreads_in d.body))
    local_defs;
  (* duplicate fields and tags, also those a spread copies *)
  let rec dups (e : rexpr) =
    match e with
    | Par _ -> ()
    | Builtin (_, args) | Ref (_, args) -> List.iter dups args
    | Rec r ->
        let seen = Hashtbl.create 8 in
        List.iter
          (fun m ->
            let keys, p =
              match m with
              | RField f -> ([ f.key ], f.kpos)
              | RSpread (d, p) -> (List.map (fun ((f : rfield), _) -> f.key) (spread_fields d), p)
            in
            List.iter
              (fun k ->
                if Hashtbl.mem seen k then fail p "duplicate-field" ("the field " ^ Error.quote k ^ " twice");
                Hashtbl.replace seen k ())
              keys;
            match m with RField f -> dups f.fty | RSpread _ -> ())
          r.members
    | Var v ->
        let seen = Hashtbl.create 8 in
        List.iter
          (fun a ->
            let tags, p =
              match a with
              | RCase c -> ([ c.tag ], c.tpos)
              | RVSpread (d, p) -> (List.map (fun ((c : rcase), _) -> c.tag) (spread_cases d), p)
            in
            List.iter
              (fun k ->
                if Hashtbl.mem seen k then fail p "duplicate-tag" ("the tag " ^ k ^ " twice");
                Hashtbl.replace seen k ())
              tags;
            match a with RCase c -> List.iter dups c.cargs | RVSpread _ -> ())
          v.alts
  in
  if not lenient then List.iter (fun d -> dups d.body) local_defs;
  (* record cases (spec §15): one argument that is a record, a parameter of
     the definition never counting as one; a case whose record has a field
     _tag or _args has no schema-based JSON form (§16.3) *)
  let rec cases (e : rexpr) env =
    match e with
    | Par _ -> ()
    | Builtin (_, args) | Ref (_, args) -> List.iter (fun a -> cases a env) args
    | Rec r -> List.iter (function RField f -> cases f.fty env | RSpread _ -> ()) r.members
    | Var v ->
        List.iter
          (function
            | RCase c ->
                List.iter (fun a -> cases a env) c.cargs;
                (match c.cargs with
                | [ a ] -> (
                    match whnf a env with
                    | Rec r, renv, _ ->
                        c.record_case <- true;
                        if List.exists (fun ((f : rfield), _) -> f.key = "_tag" || f.key = "_args") (flat_fields r renv) then
                          warn c.tpos "no-json-form" ("the case " ^ c.tag ^ " has a field _tag or _args: no schema-based JSON form")
                    | _ -> ())
                | _ -> ())
            | RVSpread _ -> ())
          v.alts
  in
  List.iter (fun d -> cases d.body (Array.make d.arity opaque)) local_defs;
  (* the rules (rules.md §8), on the checked types *)
  let rules = Rule_load.load ~runner:lenient ~is_prelude locals file.tops in
  { defs = List.map (fun d -> (d.dname, d)) local_defs; warnings = List.rev !warnings; rules }

let exports_of (c : checked) : exports =
  let t = Hashtbl.create 16 in
  List.iter (fun (n, d) -> Hashtbl.replace t n d) c.defs;
  t

(* ── the standard modules (core §13.2) ── *)

(* A standard module's file, checked from its built-in text, its rules with
   it: the ids std/NAME#Type. A standard module imports nothing. *)
let std_file name =
  let resolve (i : A.import) = fail i.ipos "import-unavailable" ("std/" ^ name ^ " imports nothing") in
  check ~id_prefix:("std/" ^ name) ~resolve (Schema_parser.parse (List.assoc name Official.std))

(* std/time's types are built in (§15): each decodes its own tag around one
   string, which the type's rule in the module's schema checks, with the
   rule engine (rules.md §9.6), as [invalid-time] at the string. *)
let std_time : exports =
  let t = Hashtbl.create 8 in
  List.iter
    (fun (n, (d : def)) ->
      let rule = match d.lang_rule with Some r -> r | None -> fun _ -> None in
      Hashtbl.replace t n (make_def ~prelude:true ("std/time#" ^ n) n 0 (Builtin (BTime (n, rule), []))))
    (std_file "time").defs;
  t

(* std/uuid's types are those of its file, their rules checked like any. *)
let std_uuid : exports = exports_of (std_file "uuid")

let std_module ipos name : exports =
  match name with
  | "time" -> std_time
  | "uuid" -> std_uuid
  | "money" ->
      fail ipos "unknown-module" "std/money is no standard module any more: import @haus-fmt/money (Money) instead"
  | _ -> fail ipos "unknown-module" ("no standard module std/" ^ name ^ ": the standard modules are std/time and std/uuid")

(* A schema text with no resolver: standard modules only. *)
let no_resolver (i : A.import) : exports =
  match i.module_ with
  | A.Std n -> std_module i.ipos n
  | _ -> fail i.ipos "import-unavailable" "this schema is read without a module resolver: only standard modules can be imported"

let check_text ?(id_prefix = "app") ?(resolve = no_resolver) text =
  check ~id_prefix ~resolve (Schema_parser.parse text)

let find (c : checked) name = List.assoc_opt name c.defs
