(* The types of a schema's files as they are written (spec §14, "The compiled
   schema"): each type expression a node, and what follows from the nodes
   alone, before any instance is made: where names lead, recursion that
   consumes no input (§9.9) or grows (§9.10), types that spread themselves,
   and the entries of each definition.

   The nodes of all files are in one array, each after those inside it, so
   that the nodes of a definition are one run of it. A written type nests at
   most 128 levels deep, and only that is read by recursion: references
   between definitions are followed with lists, each once. *)

module A = Schema_ast
module Tbl = Ptbl

let ( +! ) = Load_cost.( +! )

(* ── the files ── *)

(* What a name of a file stands for: a type of std/time, or the definition
   with a number, its place in the file [unit_]. *)
type target = Time of Types.builtin | Def of { unit_ : int; place : int }

type unit_ = {
  file : A.file;
  prefix : string;  (** the first part of its types' ids *)
  package : (string * string) option;
  standard : bool;  (** a standard module: it adds nothing to the load cost, and can't be spread *)
  scope : (string, target) Tbl.t;  (** the types its imports and definitions name *)
}

(* A warning found, its message made only if it is reported (spec §14). *)
type notice = { unit_ : int; pos : A.pos; code : string; message : unit -> string }

(* ── nodes ── *)

type wrap = Array | Map | Maybe | Secret

type kind =
  | Basic of Types.builtin
  | Bool
  | Param of int  (** a parameter of the definition, by its place *)
  | Wrap of wrap * int
  | Result of int * int
  | Named of int * int list  (** a definition applied to arguments *)
  | Record of bool * member list  (** closed *)
  | Variant of bool * member list
  | Stream  (** the whole type of a definition; its item's type is the definition's root *)

and member =
  | Field of { key : Names.name; optional : bool; dep : Types.deprecated option; ty : int; pos : A.pos }
  | Case of case
  | Spread of { def : int; pos : A.pos }

and case = { tag : Names.name; dep : Types.deprecated option; args : int list; pos : A.pos }

type node = { kind : kind; def : int;  (** the definition it is in *) pos : A.pos }

type def = {
  place : int;
  in_unit : int;
  src : A.def;
  info : Types.def;
  first : int;  (** its nodes: from [first] to [root_end], exclusive *)
  root_end : int;
  root : int;
}

(* What a record or variant has after its spreads: how many members, and
   whether a field that schema-based JSON has another use for (spec §16.3). *)
type shape = { members : int; reserved : bool }

(* Where the names from a node lead: a node that is no name, or a parameter
   of the definition the node is in, with the Secrets passed on the way. *)
type end_ = { node : int; param : int option; secrets : int }

type t = {
  units : unit_ array;
  names : Names.t;
  defs : def array;
  nodes : node array;
  ends : end_ array;
  secrets : end_ array;  (** the same through Secrets, which are counted *)
  shapes : shape array;
  copying : member list array;
      (** per record and variant, its members but for spreads that copy nothing: no instance looks at those again *)
  entries : int array;  (** per definition *)
  order : int list;  (** each definition after those it spreads and those its names stand for *)
}

(* An error at a definition: the first of the schema's. *)
exception Rejected of { def : int; error : Error.t }

let reject def (l, c) code message = raise (Rejected { def; error = { code; message; place = Error.At (l, c) } })
let quote = Error.quote

(* ── the prelude ── *)

let int_kind name lo hi = Types.BInt { iname = name; lo = Some lo; hi = Some hi }
let any_int name = Types.BInt { iname = name; lo = None; hi = None }

let builtins : (string * Types.builtin) list =
  [
    ("String", BString);
    ("Bytes", BBytes);
    ("Int", any_int "Int");
    ("Int8", int_kind "Int8" "-128" "127");
    ("Int16", int_kind "Int16" "-32768" "32767");
    ("Int32", int_kind "Int32" "-2147483648" "2147483647");
    ("Int64", int_kind "Int64" "-9223372036854775808" "9223372036854775807");
    ("UInt8", int_kind "UInt8" "0" "255");
    ("UInt16", int_kind "UInt16" "0" "65535");
    ("UInt32", int_kind "UInt32" "0" "4294967295");
    ("UInt64", int_kind "UInt64" "0" "18446744073709551615");
    ("Float32", BFloat32);
    ("Float64", BFloat64);
    ("Decimal", BDecimal);
    ("Any", BAny);
  ]

let wraps = [ ("Array", Array); ("Map", Map); ("Maybe", Maybe); ("Secret", Secret) ]
let is_prelude n = List.mem_assoc n builtins || List.mem_assoc n wraps || List.mem n [ "Bool"; "Result"; "Stream" ]

(* ── attributes ── *)

let deprecated_of (attrs : A.attr list) : Types.deprecated option =
  List.find_map
    (fun (a : A.attr) ->
      if a.aname <> "deprecated" then None
      else Some { Types.advice = (match a.args with Some [ Value.String s ] -> Some s | _ -> None) })
    attrs

let check_attributes ~fail ~notice (attrs : A.attr list) =
  ignore
    (List.fold_left
       (fun seen (a : A.attr) ->
         if a.aname = "deprecated" then begin
           if seen then fail a.apos "attribute-twice" "@deprecated twice";
           (match a.args with
           | None -> ()
           | Some [ Value.String s ] when Rule_ast.(plain_text s && (not (blank_text s)) && not (long_text s)) -> ()
           | Some _ ->
               fail a.apos "attribute-arguments"
                 "@deprecated takes nothing, or one string of at most 512 characters, not only spaces, without control or bidirectional ones");
           true
         end
         else begin
           notice a.apos "unknown-attribute" (fun () -> "an attribute this version of haus doesn't define: @" ^ quote a.aname);
           seen
         end)
       false attrs)

(* ── reading ── *)

type reading = {
  r_units : unit_ array;
  r_names : Names.t;
  first_of : int array;  (** per file, the number of its first definition *)
  heads : (A.def * Types.def) array;
  any : int -> bool;  (** definitions taken for Any (test-suite/rules/formats.md, Appendix A) *)
  closed_empty : bool;  (** `closed < >` is no error (Appendix A too) *)
  notice : notice -> unit;
  cost : Load_cost.t;
  mutable list : node list;  (** the last first *)
  mutable count : int;
}

let is_stream (d : A.def) = match d.body with A.Name ("Stream", _, _) -> true | _ -> false

(* The nodes of the definition number [d] of the file [u]. *)
let read_def r ~u ~place d =
  let src, info = r.heads.(d) in
  let unit_ = r.r_units.(u) in
  Load_cost.at r.cost d src.typos;
  let fail pos code msg = reject d pos code msg in
  let notice pos code message = if not unit_.standard then r.notice { unit_ = u; pos; code; message } in
  let first = r.count in
  let node pos kind =
    Load_cost.step r.cost 1;
    r.list <- { kind; def = d; pos } :: r.list;
    r.count <- r.count + 1;
    r.count - 1
  in
  let params = Tbl.create 4 in
  List.iteri (fun i (p, _) -> Tbl.replace params p i) src.A.params;
  let arity name pos takes args =
    let n = List.length args in
    if n <> takes then
      fail pos "wrong-arity" (Printf.sprintf "%s takes %d argument%s, not %d" (quote name) takes (if takes = 1 then "" else "s") n)
  in
  let used target pos =
    match (snd r.heads.(target)).deprecated with
    | Some dep when info.deprecated = None ->
        notice pos "deprecated" (fun () ->
            let name = quote (snd r.heads.(target)).name in
            match dep.advice with Some why when why <> "" -> name ^ " is deprecated: " ^ why | _ -> name ^ " is deprecated")
    | _ -> ()
  in
  let number u place = r.first_of.(u) + place in
  let rec ty (t : A.ty) =
    match t with
    | A.Name (n, p, args) -> named n p args
    | A.Param (n, p) -> (
        match Tbl.find_opt params n with
        | Some i -> node p (Param i)
        | None -> fail p "unknown-parameter" ("unknown parameter " ^ quote n ^ ": declare it after the type's name"))
    | A.Record x ->
        let members =
          List.map
            (function
              | A.Field f ->
                  check_attributes ~fail ~notice f.fattrs;
                  let t = ty f.fty in
                  Field { key = Names.add r.r_names f.key; optional = f.optional; dep = deprecated_of f.fattrs; ty = t; pos = f.kpos }
              | A.FSpread s -> spread s "record")
            x.members
        in
        node x.rpos (Record (x.rclosed, members))
    | A.Variant x ->
        if x.vclosed && x.alts = [] && not r.closed_empty then fail x.vpos "closed-empty-variant" "closed < > accepts nothing";
        let members =
          List.map
            (function
              | A.Case c ->
                  check_attributes ~fail ~notice c.cattrs;
                  let args = List.map ty c.args in
                  Case { tag = Names.add r.r_names c.tag; dep = deprecated_of c.cattrs; args; pos = c.tpos }
              | A.VSpread s -> spread s "variant")
            x.alts
        in
        node x.vpos (Variant (x.vclosed, members))
  and spread (s : A.spread) want =
    let invalid why = fail s.spos "invalid-spread" (quote s.sname ^ why) in
    match Tbl.find_opt unit_.scope s.sname with
    | None when is_prelude s.sname -> invalid " is a prelude type, which can't be spread"
    | None -> fail s.spos "unknown-type" ("unknown type " ^ quote s.sname)
    | Some (Time _) -> invalid " is a type of a standard module, which can't be spread"
    | Some (Def t) ->
        let target = number t.unit_ t.place in
        let x = snd r.heads.(target) in
        if x.standard then invalid " is a type of a standard module, which can't be spread";
        if x.arity > 0 then invalid " has parameters: only a type without parameters can be spread";
        if x.is_stream then invalid (" is a Stream, which can't be spread into a " ^ want);
        used target s.spos;
        Spread { def = target; pos = s.spos }
  and named n p args =
    match Tbl.find_opt unit_.scope n with
    | Some (Time b) -> arity n p 0 args; node p (Basic b)
    | Some (Def t) ->
        let target = number t.unit_ t.place in
        let x = snd r.heads.(target) in
        arity n p x.arity args;
        if x.is_stream then fail p "misplaced-stream" (quote n ^ " is a Stream: a stream is a whole file");
        used target p;
        let args = List.map ty args in
        node p (Named (target, args))
    | None -> (
        match (n, List.assoc_opt n wraps, List.assoc_opt n builtins) with
        | _, Some w, _ -> arity n p 1 args; let x = ty (List.hd args) in node p (Wrap (w, x))
        | _, _, Some b -> arity n p 0 args; node p (Basic b)
        | "Bool", _, _ -> arity n p 0 args; node p Bool
        | "Result", _, _ -> (
            arity n p 2 args;
            match List.map ty args with [ a; b ] -> node p (Result (a, b)) | _ -> assert false)
        | "Stream", _, _ -> arity n p 1 args; fail p "misplaced-stream" "Stream is only the whole type of a definition"
        | _ -> fail p "unknown-type" ("unknown type " ^ quote n))
  in
  let root =
    if r.any d then node src.typos (Basic Types.BAny)
    else begin
      check_attributes ~fail ~notice src.dattrs;
      match src.body with
      | A.Name ("Stream", p, args) when info.is_stream ->
          arity "Stream" p 1 args;
          let item = ty (List.hd args) in
          ignore (node p Stream);
          item
      | t -> ty t
    end
  in
  { place; in_unit = u; src; info; first; root_end = r.count; root }

(* ── where names lead ── *)

let max_secrets = 4

(* The end of the names from each node (through Secrets too, if [secrets]). A
   name's is that of its definition's type or, where that is a parameter,
   that of the argument given for it. A node that leads back to itself is
   recursion that consumes no input (§9.9). Each node is looked at once,
   whatever chain it is in. *)
let follow (cost : Load_cost.t) (defs : def array) (nodes : node array) ~secrets =
  let out = Array.make (Array.length nodes) { node = 0; param = None; secrets = 0 } in
  let state = Bytes.make (Array.length nodes) 'n' in
  let cap n = min n (max_secrets + 1) in
  let known n = Bytes.get state n = 'd' in
  (* the end of [n], or the node whose end it needs first *)
  let look n =
    match nodes.(n).kind with
    | Param i -> Ok { node = n; param = Some i; secrets = 0 }
    | Named (d, args) -> (
        let root = defs.(d).root in
        if not (known root) then Error root
        else
          match out.(root).param with
          | None -> Ok out.(root)
          | Some i ->
              let arg = List.nth args i in
              if known arg then Ok { (out.(arg)) with secrets = cap (out.(arg).secrets + out.(root).secrets) } else Error arg)
    | Wrap (Secret, x) when secrets -> if known x then Ok { (out.(x)) with secrets = cap (out.(x).secrets + 1) } else Error x
    | _ -> Ok { node = n; param = None; secrets = 0 }
  in
  let rec run = function
    | [] -> ()
    | n :: rest as stack -> (
        Load_cost.step cost 1;
        match look n with
        | Ok e ->
            out.(n) <- e;
            Bytes.set state n 'd';
            run rest
        | Error first when Bytes.get state first = 'b' ->
            let d = nodes.(first).def in
            reject d defs.(d).src.typos "unguarded-recursion"
              (quote defs.(d).info.name ^ " refers to itself without a record field, array element or variant payload in between")
        | Error first ->
            Bytes.set state first 'b';
            run (first :: stack))
  in
  Array.iteri (fun n _ -> if not (known n) then (Bytes.set state n 'b'; run [ n ])) nodes;
  out

(* ── components ── *)

(* The strongly connected component of each vertex of a graph, [edges.(v)]
   the vertices that [v] leads to: Tarjan's algorithm with a list in place of
   recursion. An edge between two components leads to the smaller number. *)
let components cost (edges : int list array) =
  let n = Array.length edges in
  let index = Array.make n (-1) and low = Array.make n 0 and comp = Array.make n (-1) in
  let visited = ref 0 and count = ref 0 and open_ = ref [] in
  let enter v =
    Load_cost.step cost (1 + List.length edges.(v));
    index.(v) <- !visited;
    low.(v) <- !visited;
    incr visited;
    open_ := v :: !open_
  in
  let rec close v =
    match !open_ with
    | w :: rest ->
        open_ := rest;
        comp.(w) <- !count;
        if w <> v then close v
    | [] -> ()
  in
  let rec run = function
    | [] -> ()
    | (v, w :: ws) :: rest ->
        if index.(w) < 0 then (enter w; run ((w, edges.(w)) :: (v, ws) :: rest))
        else begin
          if comp.(w) < 0 then low.(v) <- min low.(v) index.(w);
          run ((v, ws) :: rest)
        end
    | (v, []) :: rest ->
        (match rest with (u, _) :: _ -> low.(u) <- min low.(u) low.(v) | [] -> ());
        if low.(v) = index.(v) then (close v; incr count);
        run rest
  in
  for v = 0 to n - 1 do
    if index.(v) < 0 then (enter v; run [ (v, edges.(v)) ])
  done;
  comp

(* Whether each vertex reaches itself. *)
let on_cycle edges comp =
  let size = Array.make (Array.length edges) 0 in
  Array.iter (fun c -> size.(c) <- size.(c) + 1) comp;
  fun v -> size.(comp.(v)) > 1 || List.mem v edges.(v)

(* ── recursion that grows ── *)

(* The nodes directly inside a node. *)
let parts kind =
  match kind with
  | Wrap (_, x) -> [ x ]
  | Result (a, b) -> [ a; b ]
  | Named (_, args) -> args
  | Record (_, ms) | Variant (_, ms) ->
      List.concat_map (function Field f -> [ f.ty ] | Case c -> c.args | Spread _ -> []) ms
  | Basic _ | Bool | Param _ | Stream -> []

(* §9.10: an edge goes from each parameter that occurs in an argument to the
   parameter the argument is given for, expanding unless the argument is the
   parameter itself; an expanding edge on a cycle could make instances that
   grow without bound (type T a = < X (T (Pair a a)) >). An argument in which
   several parameters occur gets a vertex of its own that they lead to, so
   that the edges are linear in the text. *)
let check_growth cost (defs : def array) (nodes : node array) =
  let first = Array.make (Array.length defs) 0 in
  let params = ref 0 in
  Array.iteri (fun d (x : def) -> first.(d) <- !params; params := !params + x.info.arity) defs;
  if !params > 0 then begin
    let edges = Array.make (!params + Array.length nodes) [] in
    let edge v w = edges.(v) <- w :: edges.(v) in
    let vertex = Array.make (Array.length nodes) (-1) in
    let passes = ref [] in
    Array.iteri
      (fun n x ->
        let own = !params + n in
        let join v a =
          let w = vertex.(a) in
          if w < 0 || w = v then v
          else if v < 0 then w
          else begin
            if v <> own then edge v own;
            edge w own;
            own
          end
        in
        (match x.kind with
        | Named (d, args) ->
            List.iteri
              (fun i a ->
                if vertex.(a) >= 0 then begin
                  let target = first.(d) + i in
                  edge vertex.(a) target;
                  match nodes.(a).kind with Param _ -> () | _ -> passes := (vertex.(a), target, n) :: !passes
                end)
              args
        | _ -> ());
        let inside = parts x.kind in
        Load_cost.step cost (1 + List.length inside);
        vertex.(n) <- (match x.kind with Param i -> first.(x.def) + i | _ -> List.fold_left join (-1) inside))
      nodes;
    let comp = components cost edges in
    List.iter
      (fun (v, w, n) ->
        if comp.(v) = comp.(w) then
          let x = nodes.(n) in
          reject x.def x.pos "growing-recursion"
            (quote defs.(x.def).info.name ^ " passes a parameter, inside a bigger type, along a cycle back to itself"))
      (List.rev !passes)
  end

(* ── the order, and what spreads copy ── *)

(* The definitions, each after those it spreads, at any depth, and those its
   names stand for. *)
let order_of cost (defs : def array) (nodes : node array) (ends : end_ array) =
  let edges = Array.make (Array.length defs) [] in
  let edge d e = edges.(d) <- e :: edges.(d) in
  Array.iter
    (fun x ->
      match x.kind with
      | Record (_, ms) | Variant (_, ms) ->
          Load_cost.step cost (List.length ms);
          List.iter (function Spread s -> edge x.def s.def | _ -> ()) ms
      | _ -> ())
    nodes;
  (* the name it stands for, then that of the argument it passes through *)
  let rec stands d n =
    match nodes.(n).kind with
    | Named (e, args) -> (
        edge d e;
        match ends.(defs.(e).root).param with Some i -> stands d (List.nth args i) | None -> ())
    | _ -> ()
  in
  Array.iteri (fun d (x : def) -> stands d x.root) defs;
  let comp = components cost edges in
  let cyclic = on_cycle edges comp in
  let order = Array.make (Array.length defs) 0 in
  Array.iteri
    (fun d c ->
      if cyclic d then
        reject d defs.(d).src.typos "spread-cycle" (quote defs.(d).info.name ^ " spreads itself, directly or through another type");
      order.(c) <- d)
    comp;
  Array.to_list order

(* What each record and variant has after its spreads, and the entries of
   each definition, by arithmetic. *)
let sizes cost (defs : def array) (nodes : node array) (ends : end_ array) order =
  let shapes = Array.make (Array.length nodes) { members = 0; reserved = false } in
  let copying = Array.make (Array.length nodes) [] in
  let entries = Array.make (Array.length defs) 0 in
  let copies = function Spread s -> shapes.(ends.(defs.(s.def).root).node).members > 0 | Field _ | Case _ -> true in
  let add d want acc = function
    | Field f -> { members = acc.members +! 1; reserved = acc.reserved || f.key.text = "_tag" || f.key.text = "_args" }
    | Case _ -> { acc with members = acc.members +! 1 }
    | Spread s ->
        let e = ends.(defs.(s.def).root).node in
        (match (nodes.(e).kind, want) with
        | Record _, "record" | Variant _, "variant" when not defs.(nodes.(e).def).info.standard -> ()
        | _ -> reject d s.pos "invalid-spread" (Printf.sprintf "%s is no %s, so it can't be spread here" (quote defs.(s.def).info.name) want));
        { members = acc.members +! shapes.(e).members; reserved = acc.reserved || shapes.(e).reserved }
  in
  let shape d n want ms =
    Load_cost.step cost (1 + List.length ms);
    shapes.(n) <- List.fold_left (add d want) { members = 0; reserved = false } ms;
    copying.(n) <- (if List.for_all copies ms then ms else List.filter copies ms)
  in
  List.iter
    (fun d ->
      let x = defs.(d) in
      entries.(d) <- x.root_end - x.first;
      for n = x.first to x.root_end - 1 do
        (match nodes.(n).kind with
        | Record (_, ms) -> shape d n "record" ms
        | Variant (_, ms) -> shape d n "variant" ms
        | _ -> ());
        entries.(d) <- entries.(d) +! shapes.(n).members
      done)
    order;
  (shapes, copying, entries)

(* ── the graph ── *)

let make_info number ((unit_ : unit_), (d : A.def)) : Types.def =
  {
    number;
    id = unit_.prefix ^ "#" ^ d.name;
    name = d.name;
    arity = List.length d.params;
    is_stream = is_stream d;
    standard = unit_.standard;
    package = unit_.package;
    deprecated = deprecated_of d.dattrs;
    one_place = (match d.body with A.Variant v -> v.vclosed && (not d.paren) && d.params = [] | _ -> false);
    rule = None;
    own = None;
  }

(* Every rule of spec §14 that needs no instance is checked here. *)
let make ?(any = fun _ -> false) ?(closed_empty = false) ~notice (cost : Load_cost.t) (units : unit_ array) : t =
  let first_of = Array.make (Array.length units) 0 in
  let count = ref 0 in
  Array.iteri (fun u (x : unit_) -> first_of.(u) <- !count; count := !count + List.length x.file.defs) units;
  let heads =
    Array.to_list units
    |> List.concat_map (fun (u : unit_) -> List.map (fun d -> (u, d)) u.file.defs)
    |> List.mapi (fun number (u, d) -> (d, make_info number (u, d)))
    |> Array.of_list
  in
  let names = Names.create () in
  let r = { r_units = units; r_names = names; first_of; heads; any; closed_empty; notice; cost; list = []; count = 0 } in
  let defs =
    Array.to_list units
    |> List.mapi (fun u (x : unit_) -> List.mapi (fun place _ -> read_def r ~u ~place (first_of.(u) + place)) x.file.defs)
    |> List.concat_map Fun.id |> Array.of_list
  in
  let nodes = Array.of_list (List.rev r.list) in
  let secrets = follow cost defs nodes ~secrets:true in
  let ends = follow cost defs nodes ~secrets:false in
  check_growth cost defs nodes;
  let order = order_of cost defs nodes ends in
  let shapes, copying, entries = sizes cost defs nodes ends order in
  { units; names; defs; nodes; ends; secrets; shapes; copying; entries; order }

(* Whether the node, the one argument of a case, makes it a record case (spec
   §15), decided where it is written: names are followed to what they stand
   for, and a parameter of the definition is no record. *)
let is_record g n =
  let e = g.ends.(n) in
  e.param = None && match g.nodes.(e.node).kind with Record _ -> true | _ -> false
