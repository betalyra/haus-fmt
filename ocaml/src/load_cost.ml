(* The load cost of a schema (spec §14, "The load cost"): 32 for each entry of
   the compiled schema, and P × (P + R) for each use of a pattern
   (rules.md §7.3). It is paid before the work it stands for, so that the one
   budget bounds the work of loading. *)

type t = { mutable entries : int; mutable pairs : int }

let budget = 1 lsl 24
let per_entry = 32
let create () = { entries = 0; pairs = 0 }

(* ── saturating counts (rules.md §7.1) ── *)

let sat = 1 lsl 50
let ( +! ) a b = min sat (a + b)
let ( *! ) a b = if a = 0 || b = 0 then 0 else if a > sat / b then sat else a * b
let total c = (per_entry *! c.entries) +! c.pairs

(* Adds to the cost; `schema-too-large` at the place given if the schema is
   over the budget then. *)
let pay ?(pairs = 0) c (line, column) entries =
  c.entries <- c.entries +! entries;
  c.pairs <- c.pairs +! pairs;
  if total c > budget then
    Error.raise_at "schema-too-large" line column (Printf.sprintf "the schema costs more to load than %d (spec §14)" budget)
