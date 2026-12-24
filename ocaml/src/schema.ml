(* The schema checker (spec §13, §14): from a parsed schema file and the
   modules its imports reach to checked definitions ([Types]), with every
   error of §14 and the warnings of a schema file. *)

open Types
module A = Schema_ast
module Hashtbl = Ptbl

type entry = EBuiltin of builtin * int | EDef of def
type exports = (string, def) Hashtbl.t

type warning = { wcode : string; wline : int; wcol : int; wmessage : string }

type checked = {
  defs : (string * def) list;  (** this file's definitions, in order *)
  warnings : warning list;
  rules : Rule_load.file_rules;  (** the rules of its types, by type name (also set on the types) *)
  imports : (string * def) list;  (** the types its imports make available, by name *)
  cost : int;  (** the load cost of its own patterns (rules.md §7.8) *)
}

(* The load cost of one schema (rules.md §7.8): one sum for every file it
   loads, each once, the standard modules it imports included (their files
   are checked once per process, their cost added once per schema). *)
type load = { spent : int ref; mutable std : string list }

let new_load () = { spent = ref 0; std = [] }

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
  make_def ~prelude:true ("prelude#" ^ name) name arity (Var { vclosed = true; alts; vtable = None })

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
      else warn a.apos "unknown-attribute" ("an attribute this version of haus doesn't define: @" ^ Error.quote a.aname))
    attrs;
  !seen

(* ── checking a file ── *)

let opaque = { ce = Builtin (BAny, []); cenv = empty_env }

(* A type that decodes nothing: what the lenient check puts where a type
   can't be resolved. *)
let poison = Var { vclosed = true; alts = []; vtable = None }

(* The strongly connected components of a graph (Tarjan), linear in its
   nodes and edges: the component of each node, and each component's size.
   The checks of recursion and spreads run on it once, rather than a search
   from every definition (quadratic in a chain of 20,000 aliases). *)
let components ~(nodes : 'n list) ~(key : 'n -> 'k) ~(next : 'n -> 'n list) : ('n -> int) * (int -> int) =
  let index = Hashtbl.create 16 and low = Hashtbl.create 16 and on_stack = Hashtbl.create 16 in
  let comp = Hashtbl.create 16 and sizes = Hashtbl.create 16 in
  let counter = ref 0 and stack = ref [] and ncomp = ref 0 in
  let get t k = Option.get (Hashtbl.find_opt t k) in
  let rec visit v =
    let k = key v in
    Hashtbl.replace index k !counter;
    Hashtbl.replace low k !counter;
    incr counter;
    stack := v :: !stack;
    Hashtbl.replace on_stack k true;
    List.iter
      (fun w ->
        let kw = key w in
        match Hashtbl.find_opt index kw with
        | None ->
            visit w;
            Hashtbl.replace low k (min (get low k) (get low kw))
        | Some iw -> if Hashtbl.find_opt on_stack kw = Some true then Hashtbl.replace low k (min (get low k) iw))
      (next v);
    if get low k = get index k then begin
      let c = !ncomp in
      incr ncomp;
      let rec pop n =
        match !stack with
        | w :: rest ->
            stack := rest;
            let kw = key w in
            Hashtbl.replace on_stack kw false;
            Hashtbl.replace comp kw c;
            if kw <> k then pop (n + 1) else n + 1
        | [] -> n
      in
      Hashtbl.replace sizes c (pop 0)
    end
  in
  List.iter (fun v -> if not (Hashtbl.mem index (key v)) then visit v) nodes;
  ((fun v -> match Hashtbl.find_opt comp (key v) with Some c -> c | None -> -1), fun c -> Option.value (Hashtbl.find_opt sizes c) ~default:0)

(* Whether a node reaches itself: it is in a component of two or more, or
   has an edge to itself. *)
let on_cycle ~nodes ~key ~next =
  let comp, size = components ~nodes ~key ~next in
  fun v -> size (comp v) > 1 || List.exists (fun w -> key w = key v) (next v)

(* The cost of a standard module's patterns, added to [load] once. *)
let std_costs : (string * int) list ref = ref []

let charge_std (load : load) (i : A.import) =
  match i.module_ with
  | A.Std n when not (List.mem n load.std) -> (
      load.std <- n :: load.std;
      match List.assoc_opt n !std_costs with
      | Some c ->
          load.spent := !(load.spent) + c;
          if !(load.spent) > Rule_load.max_load_cost then
            fail i.ipos "rule-too-large"
              (Printf.sprintf "std/%s brings the schema's patterns above a load cost of %d (rules.md §7.8)" n Rule_load.max_load_cost)
      | None -> ())
  | _ -> ()

let check ?(package : (string * string) option) ?(prelude = false) ?(lenient = false) ?(load = new_load ()) ~(id_prefix : string)
    ~(resolve : A.import -> exports) (file : A.file) : checked =
  (* [lenient] (a rules batch runner, rules.md Appendix A): the errors of §14
     are not reported; what they break decodes nothing *)
  let fail p code msg = if lenient then raise Exit else fail p code msg in
  let soft f = if lenient then (try f () with Exit | Error.Haus_error _ -> ()) else f () in
  let warnings = ref [] in
  let warn (l, c) code msg = warnings := { wcode = code; wline = l; wcol = c; wmessage = msg } :: !warnings in
  let scope : (string, entry) Hashtbl.t = Hashtbl.create 16 in
  let imported = Hashtbl.create 8 in
  let imports = ref [] in
  (* imports *)
  if not lenient then
  List.iter
    (fun (i : A.import) ->
      let ex = resolve i in
      charge_std load i;
      List.iter
        (fun (n, p) ->
          if Hashtbl.mem imported n then fail p "duplicate-import" ("the type " ^ Error.quote n ^ " is imported twice");
          match Hashtbl.find_opt ex n with
          | None ->
              (* a message is built in constant time (spec §9.8): a few of
                 the module's types, each quoted, never its whole list *)
              let have = Hashtbl.fold (fun k _ acc -> k :: acc) ex [] in
              let total = List.length have in
              let shown = List.filteri (fun i _ -> i < 5) (List.sort compare have) |> List.map Error.quote in
              let more = if total > 5 then Printf.sprintf ", and %d more" (total - 5) else "" in
              fail p "unknown-import"
                (Printf.sprintf "the module has no type %s (it has: %s%s)" (Error.quote n) (String.concat ", " shown) more)
          | Some d ->
              Hashtbl.replace imported n ();
              Hashtbl.replace scope n (EDef d);
              imports := (n, d) :: !imports)
        i.names)
    file.imports;
  (* definitions: names, parameters, attributes *)
  let locals =
    List.map
      (fun (d : A.def) ->
        soft (fun () ->
            if is_prelude d.name then fail d.typos "redefine-prelude" (d.name ^ " is a prelude type, which schemas can't redefine");
            if Hashtbl.mem scope d.name then fail d.typos "duplicate-type" ("the type " ^ Error.quote d.name ^ " is defined twice, or imported and defined");
            let seen = Hashtbl.create 4 in
            List.iter
              (fun (p, pp) ->
                if p.[0] = '_' then fail pp "invalid-parameter" ("a type parameter starts with '_': " ^ Error.quote p);
                if Hashtbl.mem seen p then fail pp "invalid-parameter" ("the parameter " ^ Error.quote p ^ " twice");
                Hashtbl.replace seen p ())
              d.params);
        let is_stream = match d.body with A.Name ("Stream", _, [ _ ]) -> true | _ -> false in
        let def = make_def ~prelude ?package ~is_stream (id_prefix ^ "#" ^ d.name) d.name (List.length d.params) (Builtin (BAny, [])) in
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
        | None -> fail p "unknown-type" ("unknown type " ^ Error.quote n)
        | Some (EBuiltin (b, ar)) ->
            if List.length args <> ar then
              fail p "wrong-arity" (Printf.sprintf "%s takes %d argument%s, not %d" (Error.quote n) ar (if ar = 1 then "" else "s") (List.length args));
            if b = BStream && not top then fail p "misplaced-stream" "Stream is only the whole type of a definition";
            Builtin (b, List.map (conv params ~top:false) args)
        | Some (EDef d) ->
            if List.length args <> d.arity then
              fail p "wrong-arity" (Printf.sprintf "%s takes %d argument%s, not %d" (Error.quote n) d.arity (if d.arity = 1 then "" else "s") (List.length args));
            if d.is_stream then fail p "misplaced-stream" (Error.quote n ^ " is a Stream: a stream is a whole file");
            if d.deprecated then warn p "deprecated" (Error.quote n ^ " is deprecated");
            Ref (d, List.map (conv params ~top:false) args))
    | A.Param (n, p) -> (
        let rec index i = function [] -> None | (x, _) :: r -> if x = n then Some i else index (i + 1) r in
        match index 0 params with
        | Some i -> Par i
        | None -> fail p "unknown-parameter" ("unknown parameter " ^ Error.quote n ^ ": declare it after the type's name"))
    | A.Record r ->
        Rec
          {
            rclosed = r.rclosed;
            rtable = None;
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
            vtable = None;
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
    | None -> fail s.spos "unknown-type" ("unknown type " ^ Error.quote s.sname)
    | Some (EBuiltin _) -> fail s.spos "invalid-spread" (Error.quote s.sname ^ " is a prelude type, which can't be spread")
    | Some (EDef d) ->
        if d.prelude then fail s.spos "invalid-spread" (Error.quote s.sname ^ " is a prelude or standard type, which can't be spread");
        if d.arity > 0 then fail s.spos "invalid-spread" (Error.quote s.sname ^ " has parameters: only a type without parameters can be spread");
        if d.is_stream then fail s.spos "invalid-spread" (Error.quote s.sname ^ " is a Stream, which can't be spread");
        if d.deprecated then warn s.spos "deprecated" (Error.quote s.sname ^ " is deprecated");
        d
  in
  List.iter (fun ((d : A.def), def) -> def.body <- conv d.params ~top:true d.body) locals;
  let local_defs = List.map snd locals in
  let local_ids = Hashtbl.create 16 in
  List.iter (fun ((a : A.def), d) -> if not (Hashtbl.mem local_ids d.id) then Hashtbl.replace local_ids d.id a.typos) locals;
  let is_local d = Hashtbl.mem local_ids d.id in
  let typos d = match Hashtbl.find_opt local_ids d.id with Some p -> p | None -> (0, 0) in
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
  let ug_on_cycle = on_cycle ~nodes:local_defs ~key:(fun d -> d.id) ~next:ug_edges in
  List.iter
    (fun d ->
      if ug_on_cycle d then
        if lenient then d.body <- poison
        else fail (typos d) "unguarded-recursion" (Error.quote d.dname ^ " refers to itself without a record field, array element or variant payload in between"))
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
  (* an edge s -> t lies on a cycle when t reaches s: s and t are in one
     strongly connected component *)
  let pkey (d, i) = (d.id, i) in
  let adj = Hashtbl.create 16 in
  List.iter
    (fun (s, t, _) -> Hashtbl.replace adj (pkey s) (t :: Option.value (Hashtbl.find_opt adj (pkey s)) ~default:[]))
    !pedges;
  let pnodes = List.concat_map (fun (s, t, _) -> [ s; t ]) !pedges in
  let pcomp, _ = components ~nodes:pnodes ~key:pkey ~next:(fun n -> Option.value (Hashtbl.find_opt adj (pkey n)) ~default:[]) in
  if not lenient then
  List.iter
    (fun (s, t, expanding) ->
      if expanding && pcomp s = pcomp t then
        fail (typos (fst s)) "growing-recursion"
          (Error.quote (fst s).dname ^ " passes a parameter, inside a bigger type, along a cycle back to itself"))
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
  let sp_on_cycle = on_cycle ~nodes:local_defs ~key:(fun d -> d.id) ~next:sp_edges in
  List.iter
    (fun d ->
      if sp_on_cycle d then if lenient then d.body <- poison else fail (typos d) "spread-cycle" (Error.quote d.dname ^ " spreads itself"))
    local_defs;
  if not lenient then
  List.iter
    (fun d ->
      List.iter
        (fun (t, p, kind) ->
          let e, _, th = whnf t.body empty_env in
          if List.exists (fun (x : def) -> x.prelude) th then
            fail p "invalid-spread" (Error.quote t.dname ^ " stands for a prelude or standard type, which can't be spread");
          match (e, kind) with
          | Rec _, `Rec | Var _, `Var -> ()
          | _, `Rec -> fail p "invalid-spread" (Error.quote t.dname ^ " is no record, so it can't be spread into a record")
          | _, `Var -> fail p "invalid-spread" (Error.quote t.dname ^ " is no variant, so it can't be spread into a variant"))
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
                if Hashtbl.mem seen k then fail p "duplicate-tag" ("the tag " ^ Error.quote k ^ " twice");
                Hashtbl.replace seen k ())
              tags;
            match a with RCase c -> List.iter dups c.cargs | RVSpread _ -> ())
          v.alts
  in
  if not lenient then List.iter (fun d -> dups d.body) local_defs;
  let check_expanded (d : def) =
    let pos = typos d in
    let nodes = ref 0 in
    let binds = ref 0 in
    let seen_rec = ref [] in
    let seen_var = ref [] in
    let bump () =
      incr nodes;
      if !nodes > 65536 then fail pos "type-too-deep" "type expands to more than 65536 nodes"
    in
    let stack = ref [ (d.body, 0, empty_env, [ d ]) ] in
    while !stack <> [] do
      match !stack with
      | [] -> ()
      | (e, depth, env, active) :: rest -> (
          stack := rest;
          if depth > 256 then fail pos "type-too-deep" "type expands deeper than 256 levels";
          match e with
          | Par i ->
              if i < Array.length env then
                let c = env.(i) in
                stack := (c.ce, depth, c.cenv, active) :: !stack
          | Builtin (_, args) ->
              bump ();
              List.iter (fun a -> stack := (a, depth + 1, env, active) :: !stack) args
          | Ref (t, args) ->
              if t.prelude then (
                bump ();
                List.iter (fun a -> stack := (a, depth + 1, env, active) :: !stack) args)
              else if t.arity > 0 && List.length args = t.arity && !binds < 512 && not (List.memq t active) then (
                match t.body with
                | Builtin _ | Ref _ | Par _ ->
                    incr binds;
                    let nenv = Array.of_list (List.map (fun a -> { ce = a; cenv = env }) args) in
                    stack := (t.body, depth, nenv, t :: active) :: !stack
                | Rec _ | Var _ -> bump ())
              else bump ()
          | Rec r -> (
              match List.assq_opt r !seen_rec with
              | Some prev when prev >= depth -> ()
              | prev ->
                  if prev = None then bump ();
                  seen_rec := (r, depth) :: !seen_rec;
                  List.iter
                    (function
                      | RField f -> stack := (f.fty, depth + 1, env, active) :: !stack
                      | RSpread (sd, _) ->
                          List.iter
                            (fun ((f : rfield), senv) -> stack := (f.fty, depth + 1, senv, active) :: !stack)
                            (spread_fields sd))
                    r.members)
          | Var v -> (
              match List.assq_opt v !seen_var with
              | Some prev when prev >= depth -> ()
              | prev ->
                  if prev = None then bump ();
                  seen_var := (v, depth) :: !seen_var;
                  List.iter
                    (function
                      | RCase c -> List.iter (fun a -> stack := (a, depth + 1, env, active) :: !stack) c.cargs
                      | RVSpread (sd, _) ->
                          List.iter
                            (fun ((c : rcase), senv) ->
                              List.iter (fun a -> stack := (a, depth + 1, senv, active) :: !stack) c.cargs)
                            (spread_cases sd))
                    v.alts))
    done
  in
  if not lenient then List.iter check_expanded local_defs;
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
                          warn c.tpos "no-json-form" ("the case " ^ Error.quote c.tag ^ " has a field _tag or _args: no schema-based JSON form")
                    | _ -> ())
                | _ -> ())
            | RVSpread _ -> ())
          v.alts
  in
  List.iter (fun d -> cases d.body (Array.make d.arity opaque)) local_defs;
  (* the rules (rules.md §8), on the checked types *)
  let before = !(load.spent) in
  let rules = Rule_load.load ~budget:load.spent ~runner:lenient ~is_prelude locals file.tops in
  { defs = List.map (fun d -> (d.dname, d)) local_defs; warnings = List.rev !warnings; rules; imports = List.rev !imports; cost = !(load.spent) - before }

let exports_of (c : checked) : exports =
  let t = Hashtbl.create 16 in
  List.iter (fun (n, d) -> Hashtbl.replace t n d) c.defs;
  t

(* ── the standard modules (core §13.2) ── *)

(* A standard module's file, checked from its built-in text, its rules with
   it: the ids std/NAME#Type. A standard module imports nothing. *)
let std_file name =
  let resolve (i : A.import) = fail i.ipos "import-unavailable" ("std/" ^ name ^ " imports nothing") in
  let c = check ~prelude:true ~id_prefix:("std/" ^ name) ~resolve (Schema_parser.parse (List.assoc name Official.std)) in
  std_costs := (name, c.cost) :: !std_costs;
  c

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
  | _ -> fail ipos "unknown-module" ("no standard module std/" ^ Error.quote name ^ ": the standard modules are std/time and std/uuid")

(* A schema text with no resolver: standard modules only. *)
let no_resolver (i : A.import) : exports =
  match i.module_ with
  | A.Std n -> std_module i.ipos n
  | _ -> fail i.ipos "import-unavailable" "this schema is read without a module resolver: only standard modules can be imported"

(* A schema text with no file name has the id ./schema (§13.3, "text-schema"). *)
let check_text ?(id_prefix = "./schema") ?(resolve = no_resolver) ?load text =
  check ?load ~id_prefix ~resolve (Schema_parser.parse text)

let find (c : checked) name = List.assoc_opt name c.defs
