(* The types of a compiled schema (spec §14, "The compiled schema"), which the
   decoder runs on: a graph in which each type of a definition or of an
   instance is there once. Names lead to instances ([Named]); a member copied
   by a spread is the member itself, with the types it has where it is
   written. *)

type int_kind = { iname : string; lo : string option; hi : string option }

(* A type's rule (rules.md), checked on a decoded value: the message of the
   failure, or [None] when the value passes, and the steps it took (spec §15,
   "The cost of decoding"). *)
type rule = Decoded.t -> string option * int

type builtin =
  | BString
  | BBytes
  | BInt of int_kind
  | BFloat64
  | BFloat32
  | BDecimal
  | BAny
  | BTime of string * rule
      (** a std/time type: its tag, and its rule from the module's schema,
          which decides which strings it takes (core §15: [invalid-time]) *)

(* `@deprecated`, with its advice if it has one. *)
type deprecated = { advice : string option }

type ty = {
  tid : int;  (** its number among the types of the schema *)
  shape : shape;
  mutable secret_inside : bool;  (** a Secret stands in it, at any depth, or it is one (spec §15, "Secrets") *)
}

and shape =
  | Builtin of builtin
  | Array of ty
  | Map of ty
  | Secret of ty
  | Record of record
  | Variant of variant
  | Named of inst

and record = {
  closed : bool;
  fields : field array;  (** in the order of the text, those of a spread at its place *)
  by_key : int array;  (** the places of the fields, in the order of their keys' numbers *)
  required : int;  (** how many are written without `?` *)
  keys : Names.t;
}

and field = { key : Names.name; optional : bool; fdeprecated : deprecated option; fty : ty }

and variant = {
  vclosed : bool;
  cases : case array;
  by_tag : case array;
  tags : Names.t;
}

and case = { tag : Names.name; cdeprecated : deprecated option; payload : payload; cid : int  (** its number, as [tid] *) }

and payload =
  | Nothing
  | Fields of ty  (** one argument that is a record, itself or through names: a record case (spec §15) *)
  | Args of ty array

(* A definition, or a generic one applied to arguments. *)
and inst = {
  iid : int;  (** its number, as [tid] *)
  def : def;
  args : ty list;
  mutable body : ty;  (** of a `Stream a`, the type of its items *)
  mutable last : inst;  (** where its names lead: the instance whose body is no name *)
  mutable led : bool;  (** whether [last] has been found *)
}

and def = {
  number : int;  (** among the definitions of the schema *)
  id : string;  (** the type id: std/time#Date, @acme/x@1#T, ./schema#T, … *)
  name : string;
  arity : int;
  is_stream : bool;
  standard : bool;  (** a type of a standard module *)
  package : (string * string) option;  (** the package's name and major version *)
  deprecated : deprecated option;
  one_place : bool;  (** written directly as a closed variant, which a nested binder may read (rules.md §4.2) *)
  mutable rule : rule option;
  mutable own : inst option;  (** the definition itself, if it has no parameters *)
}

(* Where the names from a type lead: a type that is no name. *)
let resolve ty = match ty.shape with Named i -> i.last.body | _ -> ty

let field_name (f : field) = f.key
let case_name (c : case) = c.tag

let make_record ~closed ~keys fields =
  let required = Array.fold_left (fun n f -> if f.optional then n else n + 1) 0 fields in
  { closed; fields; by_key = Names.sorted (fun i -> fields.(i).key) (Array.init (Array.length fields) Fun.id); required; keys }

let make_variant ~closed ~tags cases = { vclosed = closed; cases; by_tag = Names.sorted case_name cases; tags }

(* How many fields are compared one by one: most are told apart by their
   lengths. *)
let looks = 24

(* The place among [r.fields] of the field with a key, or -1. Data mostly has
   its fields in the schema's order, some left out, so the ones from [hint]
   on are tried first, then those before it, then the names. *)
let field (r : record) ~hint key =
  let n = Array.length r.fields in
  let rec go i left =
    if left > 0 then
      let i = if i < n then i else 0 in
      if Names.same r.fields.(i).key.text key then i else go (i + 1) (left - 1)
    else if n <= looks then -1
    else
      match Names.find r.keys key with
      | None -> -1
      | Some name -> Option.value (Names.search (fun i -> r.fields.(i).key) r.by_key name.number) ~default:(-1)
  in
  go hint (Int.min looks n)

(* The case of a tag: a few are compared one by one. *)
let case (v : variant) tag =
  let n = Array.length v.cases in
  if n <= 4 then
    let rec go i = if i >= n then None else if Names.same v.cases.(i).tag.text tag then Some v.cases.(i) else go (i + 1) in
    go 0
  else match Names.find v.tags tag with None -> None | Some n -> Names.search case_name v.by_tag n.number
