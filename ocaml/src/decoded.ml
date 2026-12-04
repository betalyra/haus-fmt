(* The decoded tree (spec §15): the binding's generic result of decoding a
   value with a schema, and what a type's rule is checked on (rules.md §2.3).
   [Decode] re-exports it as [Decode.t].

   A [Secret] holds its value in a closure, so that printing the tree never
   shows it; [reveal] gives it out. The tree is not a haus value: [Decode.encode]
   writes it back. *)

type t =
  | Int of string  (** the integer, normalized: -0 is 0 *)
  | Float of float * bool  (** the float; true for a Float32 *)
  | Dec of string  (** a Decimal: its literal *)
  | Str of string
  | Byt of string
  | Arr of t list
  | Map of (string * t) list
  | Rec of (string * t) list  (** the fields the type lists, as written *)
  | Case of string * t list * bool  (** a listed tag; true for a record case *)
  | Unknown of string * Value.t list  (** a tag an open variant doesn't list *)
  | Any of Value.t
  | Secret of secret
  | Time of string * string  (** a std/time value: its tag and its text *)
  | Hosted of string * t  (** a codec's host value (the runner's wrapper), by type id *)

and secret = { reveal : unit -> t }

let reveal (s : secret) = s.reveal ()
