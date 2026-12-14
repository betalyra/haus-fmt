(* haus values (spec §1). Each container records its size and depth (spec
   §7, "Values built in code", "Size") when it is built: one addition per
   part, so that a value whose parts are shared is counted as it is written
   out, without walking it. *)

module SSet = Set.Make (String)

type t =
  | Number of string
  | String of string
  | Bytes of string
  | Array of t list * meta
  | Record of (string * t) list * meta
  | Variant of string * t list * meta

(* A container's size and depth in one integer: the size saturates at 2^40,
   the depth at 2^20 - 1, far above any limit. *)
and meta = int

let depth_bits = 20
let depth_cap = (1 lsl depth_bits) - 1
let size_cap = 1 lsl 40
let pack size depth = (min size size_cap lsl depth_bits) lor min depth depth_cap

let size = function
  | Number _ | String _ | Bytes _ -> 1
  | Array (_, m) | Record (_, m) | Variant (_, _, m) -> m lsr depth_bits

let depth = function
  | Number _ | String _ | Bytes _ -> 0
  | Array (_, m) | Record (_, m) | Variant (_, _, m) -> m land depth_cap

(* One plus the parts' sizes, one plus the deepest part's depth (spec §7). *)
let meta_of (parts : t list) =
  let rec go s d = function [] -> pack (1 + s) (1 + d) | x :: r -> go (min size_cap (s + size x)) (max d (depth x)) r in
  go 0 0 parts

let meta_of_fields (fs : (string * t) list) =
  let rec go s d = function [] -> pack (1 + s) (1 + d) | (_, x) :: r -> go (min size_cap (s + size x)) (max d (depth x)) r in
  go 0 0 fs

(* A tag alone is at depth 0; a record payload counts as one level with its
   record, the shorter spelling `Tag { … }` (spec §7, "Nesting depth"). *)
let meta_of_args (args : t list) =
  match args with
  | [] -> pack 1 0
  | [ (Record _ as r) ] -> pack (1 + size r) (depth r)
  | _ -> meta_of args

let fail code message = raise (Error.Haus_error { code; message; place = Error.Nowhere })

let is_tag s =
  String.length s > 0
  && (match s.[0] with 'A' .. 'Z' -> true | _ -> false)
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) s

let is_ident s =
  String.length s > 0
  && (match s.[0] with 'a' .. 'z' | '_' -> true | _ -> false)
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) s

(* ── the checks of values built in code, with the default limits (spec §7) ── *)

let lim = Limits.default

let check_text what s =
  if not (Utf8.is_valid s) then fail "cannot-encode" (what ^ " that isn't valid UTF-8")

(* A text's length in characters, counted only when its bytes could be over. *)
let over_length s = String.length s > lim.max_string_length && Utf8.length s > lim.max_string_length

let check_container m =
  if m land depth_cap > lim.max_depth then
    fail "nesting-too-deep" (Printf.sprintf "the value would be nested deeper than %d levels" lim.max_depth);
  if m lsr depth_bits > lim.max_nodes then
    fail "too-many-nodes" (Printf.sprintf "the value would write more than %d values" lim.max_nodes)

let number text =
  match Number.normalize ~max_length:lim.max_number_length ~max_exponent:lim.max_exponent text with
  | Ok n -> Number n
  | Error "number-too-long" -> fail "number-too-long" (Printf.sprintf "a number literal longer than %d characters" lim.max_number_length)
  | Error "exponent-too-large" -> fail "exponent-too-large" (Printf.sprintf "an exponent larger than %d" lim.max_exponent)
  | Error _ -> fail "invalid-number" ("not a number literal: " ^ Error.quote text)

let string s =
  check_text "a string" s;
  if over_length s then fail "string-too-long" (Printf.sprintf "a string longer than %d characters" lim.max_string_length);
  String s

let bytes b =
  if 2 * String.length b > lim.max_string_length then
    fail "string-too-long" (Printf.sprintf "a byte string longer than %d hex digits" lim.max_string_length);
  Bytes b

let array xs =
  let m = meta_of xs in
  check_container m;
  Array (xs, m)

(* Duplicate keys are found with a sorted set: no input makes it slower than
   O(n log n) (spec §7, "Work"). *)
let record fields =
  ignore
    (List.fold_left
       (fun seen (k, _) ->
         check_text "a key" k;
         if over_length k then fail "key-too-long" (Printf.sprintf "a key longer than %d characters" lim.max_string_length);
         if SSet.mem k seen then fail "duplicate-key" ("the key " ^ Error.quote k ^ " twice");
         SSet.add k seen)
       SSet.empty fields);
  let m = meta_of_fields fields in
  check_container m;
  Record (fields, m)

(* The tag rule comes first: a tag that isn't UTF-8 (a lone surrogate's
   bytes) fails it, so it is `invalid-tag`, never `cannot-encode` (fuzz F1). *)
let variant tag args =
  if not (is_tag tag) then
    fail "invalid-tag" ("not a tag: " ^ if Utf8.is_valid tag then Error.quote tag else "(not UTF-8)");
  if String.length tag > lim.max_string_length then
    fail "tag-too-long" (Printf.sprintf "a tag longer than %d characters" lim.max_string_length);
  let m = meta_of_args args in
  check_container m;
  Variant (tag, args, m)

module Unsafe = struct
  let number n = Number n
  let string s = String s
  let bytes b = Bytes b
  let array xs = Array (xs, meta_of xs)
  let record fs = Record (fs, meta_of_fields fs)
  let variant t a = Variant (t, a, meta_of_args a)
end
