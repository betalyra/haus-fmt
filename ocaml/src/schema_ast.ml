(* The syntax tree of a schema file (grammar.ebnf, "Schema files"; spec §14).
   Every name keeps its place, a line and a column (spec §8). *)

type pos = int * int

(* An attribute: `@name` or `@name(values…)` at its `@`. *)
type attr = { aname : string; apos : pos; args : Value.t list option }

type ty =
  | Name of string * pos * ty list  (** a type name, applied to its arguments *)
  | Param of string * pos
  | Record of record
  | Variant of variant

and record = { rclosed : bool; members : member list; rpos : pos }
and member = Field of field | FSpread of spread

and field = {
  key : string;
  kpos : pos;
  optional : bool;
  fattrs : attr list;
  fty : ty;
}

and spread = { sname : string; spos : pos (* the name, after `...` *) }
and variant = { vclosed : bool; alts : alt list; vpos : pos (* the `<` *) }
and alt = Case of case | VSpread of spread
and case = { tag : string; tpos : pos; cattrs : attr list; args : ty list }

type def = {
  name : string;
  npos : pos;
  typos : pos;  (** the `type` keyword *)
  params : (string * pos) list;
  body : ty;
  dattrs : attr list;
}

type module_ref =
  | Std of string  (** std/time *)
  | Package of string * string option  (** @org/name, and the major version asked for *)
  | Path of string  (** ./common, ../shared/common (without .schema.haus) *)

type import = { ipos : pos; module_ : module_ref; names : (string * pos) list }
type file = { imports : import list; defs : def list }
