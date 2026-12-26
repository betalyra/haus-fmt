(* haus values (spec §1). Each container records its length and depth (spec
   §7.2, §7.3) when it is built: one addition per part, so that a value whose
   parts are shared is measured as it is written out, without walking it. *)

type t =
  | Number of string
  | String of string
  | Bytes of string
  | Array of t list * meta
  | Record of (string * t) list * meta
  | Variant of string * t list * meta

(* A container's length and depth in one integer: the length saturates at
   2^40, above any text a machine holds, the depth at 2^20 - 1. *)
and meta = int

let depth_bits = 20
let depth_cap = (1 lsl depth_bits) - 1
let length_cap = 1 lsl 40
let pack length depth = (Int.min length length_cap lsl depth_bits) lor Int.min depth depth_cap

let length = function
  | Number n -> String.length n
  | String s -> Escape.string_length s
  | Bytes b -> 3 + (2 * String.length b)
  | Array (_, m) | Record (_, m) | Variant (_, _, m) -> m lsr depth_bits

let depth = function
  | Number _ | String _ | Bytes _ -> 0
  | Array (_, m) | Record (_, m) | Variant (_, _, m) -> m land depth_cap

(* The length of a list of parts in brackets after [before] characters, and
   its depth. Past [most] characters no part is looked at any more, so that
   this ends for every list, one that holds itself included. *)
let meta_of_parts most before xs =
  let rec go sum deepest = function
    | x :: rest when sum <= most -> go (sum + length x + 1) (Int.max deepest (depth x)) rest
    | _ -> pack (before + Int.max 2 (sum + 1)) (1 + deepest)
  in
  go 0 0 xs

let meta_of_record most fs =
  let rec go sum deepest = function
    | (k, x) :: rest when sum <= most -> go (sum + Escape.key_length k + 1 + length x + 1) (Int.max deepest (depth x)) rest
    | _ -> pack (Int.max 2 (sum + 1)) (1 + deepest)
  in
  go 0 0 fs

(* The same for keys of [keys] characters, for a list that ends. *)
let meta_of_parsed keys fs =
  let rec go sum deepest = function
    | (_, x) :: rest -> go (sum + length x + 2) (Int.max deepest (depth x)) rest
    | [] -> pack (Int.max 2 (sum + 1)) (1 + deepest)
  in
  go keys 0 fs

let meta_of_array most xs = meta_of_parts most 0 xs

(* A tag alone is at depth 0; a record payload counts as one level with its
   record, the shorter spelling `Tag { … }` (spec §7.3). *)
let meta_of_variant most tag = function
  | [] -> pack (String.length tag) 0
  | [ (Record _ as r) ] -> pack (String.length tag + length r) (depth r)
  | args -> meta_of_parts most (String.length tag) args

let fail code message = raise (Error.Haus_error { code; message; place = Error.Nowhere })
let is_tag = Escape.is_tag
let is_ident = Escape.is_ident

(* ── the checks of values built in code (spec §7.2, §11) ── *)

let check_text what s = if not (Utf8.is_valid s) then fail "cannot-encode" (what ^ " that isn't valid UTF-8")

(* The most characters of a canonical form: two more are for the comma and
   the line break that may follow it. *)
let most (limits : Limits.t) = limits.max_text_length - 2

let check (limits : Limits.t) v =
  let n = length v in
  if n > most limits || n >= length_cap then
    fail "text-too-long" (Printf.sprintf "written out, the value would be longer than %d characters" limits.max_text_length);
  if depth v > limits.max_depth then
    fail "nesting-too-deep" (Printf.sprintf "the value would be nested deeper than %d levels" limits.max_depth);
  v

let number ?(limits = Limits.default) text =
  match Number.normalize ~max_length:limits.max_number_length ~max_exponent:limits.max_exponent text with
  | Ok n -> check limits (Number n)
  | Error "number-too-long" ->
      fail "number-too-long" (Printf.sprintf "a number literal longer than %d characters" limits.max_number_length)
  | Error "exponent-too-large" -> fail "exponent-too-large" (Printf.sprintf "an exponent larger than %d" limits.max_exponent)
  | Error _ -> fail "invalid-number" ("not a number literal: " ^ Error.quote text)

let string ?(limits = Limits.default) s =
  check_text "a string" s;
  check limits (String s)

let bytes ?(limits = Limits.default) b = check limits (Bytes b)
let array ?(limits = Limits.default) xs = check limits (Array (xs, meta_of_array (most limits) xs))

let record ?(limits = Limits.default) fields =
  let seen = Keys.create () in
  List.iter
    (fun (k, _) ->
      check_text "a key" k;
      if not (Keys.add seen k) then fail "duplicate-key" ("the key " ^ Error.quote k ^ " twice"))
    fields;
  check limits (Record (fields, meta_of_record (most limits) fields))

(* The tag rule comes first: a tag that isn't UTF-8 (a lone surrogate's
   bytes) fails it, so it is `invalid-tag`, never `cannot-encode`. *)
let variant ?(limits = Limits.default) tag args =
  if not (is_tag tag) then fail "invalid-tag" ("not a tag: " ^ Error.quote tag);
  check limits (Variant (tag, args, meta_of_variant (most limits) tag args))

module Unsafe = struct
  let number n = Number n
  let string s = String s
  let bytes b = Bytes b
  let array xs = Array (xs, meta_of_array length_cap xs)
  let record fs = Record (fs, meta_of_record length_cap fs)
  let variant t a = Variant (t, a, meta_of_variant length_cap t a)
  let parsed_record ~keys fs = Record (fs, meta_of_parsed keys fs)
end
