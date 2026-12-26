(* The decoded tree (spec §15): the binding's generic result of decoding a
   value with a schema, and what a type's rule is checked on (rules.md §2.3).
   [Decode] re-exports it as [Decode.t].

   A [Secret] holds its value in a closure: [to_string] and [pp] show
   <redacted> for it, OCaml's own printers <fun>, and comparing, hashing or
   marshalling a tree with one with the standard library fails. [reveal] gives
   it out. The tree is not a haus value: [Decode.encode] writes it back. *)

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

and secret = { reveal : unit -> t } [@@unboxed]

let reveal (s : secret) = s.reveal ()

(* A float in its one spelling (spec §15, "Floats"). *)
let float_text x ~is32 =
  if Float.is_nan x then "NaN"
  else if x = Float.infinity then "Infinity"
  else if x = Float.neg_infinity then "NegInfinity"
  else if is32 then Floats.write32 x
  else Floats.write64 x

(* What is printed of a tree: it may be the program's own, and never end. *)
let max_shown = 64 * 1024
let max_shown_depth = 1000

exception Cut

(* The tree as compact haus text, for people: every Secret as <redacted>, and
   … after 64 Ki bytes or 1000 levels. *)
let to_string (x : t) =
  let shown = Buffer.create 64 in
  let add s =
    let left = max_shown - Buffer.length shown in
    Buffer.add_string shown (if String.length s <= left then s else Utf8.prefix s left);
    if String.length s > left then raise_notrace Cut
  in
  let o = Output.make (Some (Function add)) in
  let within depth opener sep item l closer =
    Output.text o opener;
    List.iteri
      (fun i y ->
        if i > 0 then Output.text o sep;
        item (depth + 1) y)
      l;
    Output.text o closer
  in
  let any _ v = Canonical.go o [ Value v ] in
  let rec value depth y =
    if depth > max_shown_depth then raise_notrace Cut;
    Output.sync o;
    match y with
    | Int s | Dec s -> Output.text o (Utf8.repair s)
    | Float (x, is32) -> Output.text o (float_text x ~is32)
    | Str s -> Output.quoted o (Utf8.repair s)
    | Byt s -> Output.bytes o s
    | Arr l -> within depth "[" ", " value l "]"
    | Map l | Rec l -> if l = [] then Output.text o "{}" else within depth "{ " ", " field l " }"
    | Case (tag, [], _) -> Output.text o (Utf8.repair tag)
    | Case (tag, [ ((Rec _ | Map _) as r) ], _) ->
        Output.text o (Utf8.repair tag ^ " ");
        value (depth + 1) r
    | Case (tag, l, _) -> within depth (Utf8.repair tag ^ "(") ", " value l ")"
    | Unknown (tag, []) -> Output.text o (Utf8.repair tag)
    | Unknown (tag, args) -> within depth (Utf8.repair tag ^ "(") "," any args ")"
    | Any v -> any depth v
    | Secret _ -> Output.text o "<redacted>"
    | Time (tag, s) ->
        Output.text o (tag ^ "(");
        Output.quoted o (Utf8.repair s);
        Output.char o ')'
    | Hosted (_, y) -> value (depth + 1) y
  and field depth (k, y) =
    Output.key o (Utf8.repair k);
    Output.text o ": ";
    value depth y
  in
  match
    value 0 x;
    ignore (Output.finish o)
  with
  | () -> Buffer.contents shown
  | exception Cut ->
      (* what was written before the cut and not passed on yet *)
      (try ignore (Output.finish o) with Cut -> ());
      Buffer.contents shown ^ "…"

let pp formatter x = Format.pp_print_string formatter (to_string x)
