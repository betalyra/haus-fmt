(* The load cost of a schema (spec §14, "The load cost"): 32 for each entry of
   the compiled schema, and P × (P + R) for each use of a pattern
   (rules.md §7.3). It is paid before the work it stands for, so that the one
   budget bounds the work of loading. And the meter of that work (spec §14,
   "A meter for loading"). *)

type t = {
  bytes : int;  (** the length of the schema's files *)
  mutable entries : int;
  mutable pairs : int;
  mutable steps : int;
  mutable most : int;  (** the steps allowed when that was last worked out *)
  mutable def : int;  (** the definition that is being loaded, *)
  mutable pos : int * int;  (** and its place *)
}

let budget = 1 lsl 24
let per_entry = 32

(* The most steps that loading takes for each byte of the schema's files and
   each unit of its load cost: over twice the most measured, 3.8, of patterns
   of 30 wide ranges and a set of 9,000 runs in all of them. *)
let steps_per_unit = 8

(* Steps that any schema may take besides. *)
let free_steps = 65_536

(* For tests: the steps that any schema may take, whatever its cost. *)
let fixed_steps : int option ref = ref None

let create bytes = { bytes; entries = 0; pairs = 0; steps = 0; most = 0; def = 0; pos = (1, 1) }

(* ── saturating counts (rules.md §7.1) ── *)

let sat = 1 lsl 50
let ( +! ) a b = min sat (a + b)
let ( *! ) a b = if a = 0 || b = 0 then 0 else if a > sat / b then sat else a * b
let total c = (per_entry *! c.entries) +! c.pairs

exception Too_many_steps

(* Counts turns of the loops that load. No schema takes more than are
   allowed: it is a mistake in this binding, [Too_many_steps]. *)
let step c turns =
  c.steps <- c.steps + turns;
  if c.steps > c.most then begin
    c.most <- (match !fixed_steps with Some n -> n | None -> (steps_per_unit * (c.bytes + total c)) + free_steps);
    if c.steps > c.most then raise Too_many_steps
  end

(* The definition that is loaded from here on. *)
let at c def pos =
  c.def <- def;
  c.pos <- pos

let too_many_steps = "loading took more steps than this schema may take: a mistake in the binding, please report it"

(* Runs [go], which loads the definition at [pos]: too many steps are an
   error there. *)
let placed c pos go =
  c.pos <- pos;
  try go () with Too_many_steps -> Error.raise_at "step-budget" (fst c.pos) (snd c.pos) too_many_steps

(* Adds to the cost; `schema-too-large` at the place given if the schema is
   over the budget then. *)
let pay ?(pairs = 0) c (line, column) entries =
  c.entries <- c.entries +! entries;
  c.pairs <- c.pairs +! pairs;
  if total c > budget then
    Error.raise_at "schema-too-large" line column (Printf.sprintf "the schema costs more to load than %d (spec §14)" budget)
