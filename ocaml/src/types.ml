(* Checked types (spec §13–§15): what the schema checker builds from schema
   files, and what the decoder runs on. A type expression refers to the
   definition it names ([Ref]) and to the parameters of the definition it is
   written in ([Par], by index); a definition's body is read in an
   environment that gives each parameter its argument. *)

module SMap = Map.Make (String)

type int_kind = { iname : string; lo : string option; hi : string option }

type builtin =
  | BString
  | BBytes
  | BInt of int_kind
  | BFloat64
  | BFloat32
  | BDecimal
  | BAny
  | BArray
  | BMap
  | BSecret
  | BStream
  | BTime of string * (Decoded.t -> string option)
      (** a std/time type: its tag, and its rule from the module's schema,
          which decides which strings it takes (core §15: [invalid-time]) *)

type rexpr =
  | Builtin of builtin * rexpr list
  | Ref of def * rexpr list
  | Par of int
  | Rec of rrec
  | Var of rvar

and rrec = {
  rclosed : bool;
  members : rmember list;
  mutable rtable : ftable option;  (** the fields by key, made once when first decoded *)
}

and rmember = RField of rfield | RSpread of def * Schema_ast.pos
and rfield = { key : string; opt : bool; fdep : bool; fty : rexpr; kpos : Schema_ast.pos }

(* A record's fields by key, spreads copied: each with the environment of
   the spread it comes from, or [None] for the record's own. Made once per
   record type, so that decoding a record value costs O(fields log fields)
   whatever the schema, and no key can collide in it. *)
and ftable = {
  by_key : (rfield * env option) SMap.t;
  required : int;  (** the fields without `?` *)
}

and rvar = {
  vclosed : bool;
  alts : ralt list;
  mutable vtable : (rcase * env option) SMap.t option;  (** the cases by tag, spreads copied *)
}

and ralt = RCase of rcase | RVSpread of def * Schema_ast.pos

and rcase = {
  tag : string;
  cdep : bool;
  cargs : rexpr list;
  tpos : Schema_ast.pos;
  mutable record_case : bool;  (** one argument that is a record (spec §15) *)
}

and def = {
  id : string;  (** the type id: prelude#Maybe, std/time#Date, @acme/x@1#T, … *)
  dname : string;
  arity : int;
  mutable body : rexpr;
  mutable deprecated : bool;
  is_stream : bool;
  prelude : bool;  (** a type of the prelude or a standard module *)
  package : (string * string) option;  (** the package's name and major version *)
  mutable paren : bool;  (** its body is written in parentheses (rules.md §2.2, §4.2) *)
  mutable lang_rule : (Decoded.t -> string option) option;
      (** the type's rule in the rule language (rules.md): the message of the
          failure, or [None] when the value passes *)
  mutable flat : (rfield * env) list option;  (** a record's fields, spreads copied *)
  mutable flat_alts : (rcase * env) list option;
}

(* An environment: each parameter's argument, as a type with the
   environment it is read in. *)
and env = clo array
and clo = { ce : rexpr; cenv : env }

let empty_env : env = [||]

(* A type in weak head normal form: a builtin, record or variant, with the
   environment its parts are read in, and the definitions its names went
   through (the last first). *)
let rec whnf ?(through = []) (e : rexpr) (env : env) =
  match e with
  | Par i -> whnf ~through env.(i).ce env.(i).cenv
  | Ref (d, args) ->
      let env' = Array.of_list (List.map (fun a -> { ce = a; cenv = env }) args) in
      whnf ~through:(d :: through) d.body env'
  | _ -> (e, env, through)

(* A record's fields with the spreads copied, each with its environment. *)
let rec flat_fields (r : rrec) (env : env) : (rfield * env) list =
  List.concat_map
    (function
      | RField f -> [ (f, env) ]
      | RSpread (d, _) -> spread_fields d)
    r.members

and spread_fields d =
  match d.flat with
  | Some l -> l
  | None ->
      let l =
        match whnf d.body empty_env with
        | Rec r, env, _ -> flat_fields r env
        | _ -> []
      in
      d.flat <- Some l;
      l

let rec flat_cases (v : rvar) (env : env) : (rcase * env) list =
  List.concat_map
    (function
      | RCase c -> [ (c, env) ]
      | RVSpread (d, _) -> spread_cases d)
    v.alts

and spread_cases d =
  match d.flat_alts with
  | Some l -> l
  | None ->
      let l =
        match whnf d.body empty_env with
        | Var v, env, _ -> flat_cases v env
        | _ -> []
      in
      d.flat_alts <- Some l;
      l

(* The tables of a record or variant type, made when first needed and kept
   on it. A schema is used from several domains at once: two may make the
   same table, and either is kept (the value is the same). *)
let record_table (r : rrec) : ftable =
  match r.rtable with
  | Some t -> t
  | None ->
      let own = List.concat_map (function RField f -> [ (f, None) ] | RSpread (d, _) -> List.map (fun (f, e) -> (f, Some e)) (spread_fields d)) r.members in
      let by_key = List.fold_left (fun m ((f : rfield), e) -> if SMap.mem f.key m then m else SMap.add f.key (f, e) m) SMap.empty own in
      let required = SMap.fold (fun _ ((f : rfield), _) n -> if f.opt then n else n + 1) by_key 0 in
      let t = { by_key; required } in
      r.rtable <- Some t;
      t

let variant_table (v : rvar) =
  match v.vtable with
  | Some t -> t
  | None ->
      let own = List.concat_map (function RCase c -> [ (c, None) ] | RVSpread (d, _) -> List.map (fun (c, e) -> (c, Some e)) (spread_cases d)) v.alts in
      let t = List.fold_left (fun m ((c : rcase), e) -> if SMap.mem c.tag m then m else SMap.add c.tag (c, e) m) SMap.empty own in
      v.vtable <- Some t;
      t

let make_def ?(prelude = false) ?package ?(is_stream = false) id name arity body =
  {
    id;
    dname = name;
    arity;
    body;
    deprecated = false;
    is_stream;
    prelude;
    package;
    paren = false;
    lang_rule = None;
    flat = None;
    flat_alts = None;
  }
