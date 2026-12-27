(* Decoding with a schema (spec §15), and checking (§14, "Every error"): a
   haus value and a checked type give a decoded tree, or errors at places.

   The decoded tree ([Decoded.t], re-exported here) is the binding's generic
   result. Each type's rule (rules.md) is checked on it where the type is
   decoded, after its parts and before its codec (§9.1).

   The work is linear in the value, whatever the schema (§15, "The cost of
   decoding"): each value is visited once, its names lead to their type in one
   step, and only the fields that are there are looked at. *)

open Types
module Numbers = Map.Make (Int)

type t = Decoded.t =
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

and secret = Decoded.secret = { reveal : unit -> t } [@@unboxed]

let reveal = Decoded.reveal

(* ── places (spec §15) ── *)

type step = K of string | I of int

(* The path of the steps, the last one first. With [cut], a key longer than
   40 characters as shown is cut; at most those are looked at. *)
let path_string ?(cut = false) (rev_steps : step list) =
  let b = Buffer.create 16 in
  Buffer.add_char b '$';
  List.iter
    (function
      | I i -> Buffer.add_string b (Printf.sprintf "[%d]" i)
      | K k when (String.length k <= Error.max_quoted || not cut) && Value.is_ident k ->
          Buffer.add_char b '.';
          Buffer.add_string b k
      | K k ->
          Buffer.add_char b '[';
          if cut then Buffer.add_string b ("\"" ^ Error.quote_key k ^ "\"") else Escape.add_string b (Utf8.repair k);
          Buffer.add_char b ']')
    (List.rev rev_steps);
  Buffer.contents b

(* An error with a place; [detail] is the type id of a `rule-rejected` or a
   `codec-rejected`. In the one error that ends a decode or an encode, [path]
   has its keys whole; in the issues of a check, long keys are cut. *)
type error = { code : string; path : string; message : string; detail : string option }

(* [Stopped]: the check stopped reporting errors or hints at its cap (spec
   §14, "Every error"), with what it says about it. *)
type issue = Err of error | Hint of string * string | Syntax of Error.t | Stopped of string

exception Failed of error

(* The caps of a check that reports every error (spec §14), for the whole
   check, a stream's items together: it stops after 200 errors, and counts the
   hints after 200. Nothing is made for those past the caps. *)
let max_errors = 200
let max_hints = 200

(* ── the program's codecs (core §13.4, spec/packages.md §7): they choose
   host types, after the schema's check, and carry no rules ── *)

type codec = { cdecode : t -> (t, string) result; cencode : t -> t }

(* [chains]: for the instances met so far, by their numbers, the codecs of
   the names from each on, so that a value costs one step for each codec and
   none for the other names. A decode that loses another's entry finds it
   again. *)
type config = { codec_of : string -> codec option; mutable chains : (string * codec) list Numbers.t }

(* The codecs of one schema, by type id. *)
let config codec_of = { codec_of; chains = Numbers.empty }

let no_config = config (fun _ -> None)

let rec codecs cfg (i : inst) =
  let rec go way (i : inst) =
    match Numbers.find_opt i.iid cfg.chains with
    | Some known -> (way, known)
    | None -> ( match i.body.shape with Named next -> go (i :: way) next | _ -> (i :: way, []))
  in
  match go [] i with
  | [], known -> known
  | way, known ->
      ignore
        (List.fold_left
           (fun known (i : inst) ->
             let own = match cfg.codec_of i.def.id with Some c -> (i.def.id, c) :: known | None -> known in
             cfg.chains <- Numbers.add i.iid own cfg.chains;
             own)
           known way);
      codecs cfg i

(* ── the meter (spec §9, item 8; §15, "The cost of decoding") ── *)

(* The most steps of a decode: for each value of the input, for each
   character of its strings, numbers, tags and keys and hex digit of its
   bytes, and once. Characters are counted as their bytes of UTF-8, in the
   steps and in what they allow. *)
let steps_per_value = 101
let steps_per_character = 65
let steps_once = 1024

(* The characters of a value itself, without its keys and its parts. *)
let characters (v : Value.t) =
  match v with
  | Number s | String s | Variant (s, _, _) -> String.length s
  | Bytes s -> 2 * String.length s
  | Array _ | Record _ -> 0

(* The most steps that decoding [v] may take. *)
let allowed (v : Value.t) =
  let rec go n = function
    | [] -> n
    | [] :: rest -> go n rest
    | ((v : Value.t) :: more) :: rest -> (
        let n = n + steps_per_value + (steps_per_character * characters v) in
        match v with
        | Array (xs, _) | Variant (_, xs, _) -> go n (xs :: more :: rest)
        | Record (fs, _) ->
            let keys = List.fold_left (fun sum (k, _) -> sum + String.length k) 0 fs in
            go (n + (steps_per_character * keys)) (List.map snd fs :: more :: rest)
        | Number _ | String _ | Bytes _ -> go n (more :: rest))
  in
  go steps_once [ [ v ] ]

(* ── decoding ── *)

type ctx = {
  cfg : config;
  first : bool;  (** stop at the first error *)
  hints_on : bool;
  rules : bool;  (** check the types' rules (off for a rule's examples, rules.md §4.4) *)
  cut : bool;  (** cut long keys in paths *)
  encoding : bool;  (** the value is to be written, not one that was read *)
  refuse_secrets : bool;
  mutable differs : bool;  (** when encoding: what was decoded is written as another value *)
  mutable issues : issue list;  (** reversed *)
  mutable errors : int;
  mutable hints : int;  (** hints found, reported or not *)
  mutable hiding : bool;  (** inside a Secret, where nothing is said *)
  mutable root : Value.t;  (** the value that the steps are counted for *)
  mutable steps : int;
  mutable most : int;
  mutable counted : bool;  (** [most] is what [root] allows *)
}

(* The end of a decode or a check, and of a Secret's content. *)
exception Stop
exception Hidden

let context ?(cfg = no_config) ?(rules = true) ?(encoding = false) ?(refuse_secrets = false) ~first ~hints ~cut () =
  {
    cfg;
    first;
    hints_on = hints;
    rules;
    cut;
    encoding;
    refuse_secrets;
    differs = false;
    issues = [];
    errors = 0;
    hints = 0;
    hiding = false;
    root = Value.array [];
    steps = 0;
    most = 0;
    counted = false;
  }

(* Reports an error; [message] is made only if it is shown. *)
let error ctx code path ?detail message =
  if ctx.hiding then raise_notrace Hidden;
  if ctx.errors >= max_errors then begin
    ctx.issues <- Stopped (Printf.sprintf "the check stopped after %d errors" max_errors) :: ctx.issues;
    raise_notrace Stop
  end;
  ctx.issues <- Err { code; path = path_string ~cut:ctx.cut path; message = message (); detail } :: ctx.issues;
  ctx.errors <- ctx.errors + 1;
  if ctx.first then raise_notrace Stop

let hint ctx code path =
  if ctx.hints_on && not ctx.hiding then begin
    if ctx.hints < max_hints then ctx.issues <- Hint (code, path_string ~cut:ctx.cut (path ())) :: ctx.issues;
    ctx.hints <- ctx.hints + 1
  end

(* Counts [n] steps. The input is counted only when they are more than it
   surely allows: 8 for each character of the canonical form, whose length the
   value has. (An escaped character, the longest, has 8 and allows 65; what
   else a value is written with has at most 7, and it allows 101.) *)
let count ctx path n =
  ctx.steps <- ctx.steps + n;
  if ctx.steps > ctx.most && not ctx.counted then begin
    ctx.counted <- true;
    ctx.most <- allowed ctx.root
  end;
  if ctx.steps > ctx.most then begin
    ctx.hiding <- false;
    error ctx "step-budget" path (fun () ->
        Printf.sprintf "decoding takes more than %d steps, more than any schema needs for this value" ctx.most);
    raise_notrace Stop
  end

let kind (v : Value.t) =
  match v with
  | Number _ -> "a number"
  | String _ -> "a string"
  | Bytes _ -> "a byte string"
  | Array _ -> "an array"
  | Record _ -> "a record"
  | Variant _ -> "a variant"

(* What was found where [ty] was expected. Where a Secret stands in the type,
   the value may be that secret: only its kind is named (spec §15). *)
let found ty (v : Value.t) =
  match v with Variant (t, _, _) when not (resolve ty).secret_inside -> "the tag " ^ Error.quote t | _ -> kind v

(* What decoding gives for a value that isn't valid, once its errors are
   reported: this very block, which no other value is ([==]). *)
let invalid = Int "invalid"

let secret_refused = "a Secret is written only with reveal_secrets (the value isn't shown)"

let mismatch ctx path ty what v =
  error ctx "type-mismatch" path (fun () -> Printf.sprintf "expected %s, found %s" what (found ty v));
  invalid

(* Is the normalized literal a whole number (spec §15)? *)
let is_whole n =
  let first = if String.length n > 0 && n.[0] = '-' then 1 else 0 in
  let rec digits i = i >= String.length n || (n.[i] >= '0' && n.[i] <= '9' && digits (i + 1)) in
  String.length n > first && digits first

(* Compare two integers written as decimal digits with an optional '-'. *)
let compare_int a b =
  let neg s = String.length s > 0 && s.[0] = '-' in
  let magnitudes a b = match Int.compare (String.length a) (String.length b) with 0 -> String.compare a b | c -> c in
  match (neg a, neg b) with
  | false, false -> magnitudes a b
  | true, true -> magnitudes b a
  | true, false -> -1
  | false, true -> 1

let rec decode ctx (ty : ty) (v : Value.t) (path : step list) : t =
  match ty.shape with
  | Named i -> (
      match decode ctx i.last.body v path with
      | x when x == invalid -> invalid
      | x -> (
          (* the type's rule, then the codecs of the names, from the inside
             out (rules.md §9.1): only the last name's type can have a rule *)
          match rejected ctx i.last.def x path with
          | Some message ->
              error ctx "rule-rejected" path ~detail:i.last.def.id (fun () -> message);
              invalid
          | None -> if ctx.cfg == no_config then x else hosted ctx (List.rev (codecs ctx.cfg i)) x path))
  | shape -> (
      (* a Secret takes a step, and its content the characters *)
      count ctx path (match shape with Secret _ -> 1 | _ -> 1 + characters v);
      match (shape, v) with
      | Builtin b, _ -> builtin ctx b ty v path
      | Record r, Record (fs, _) -> record ctx r fs path
      | Record _, _ -> mismatch ctx path ty "a record" v
      | Variant x, Variant (tag, args, _) -> variant ctx ty x tag args path
      | Variant _, _ -> mismatch ctx path ty "a variant" v
      | Array a, Array (xs, _) ->
          let rec items ok i out = function
            | [] -> if ok then Arr (List.rev out) else invalid
            | x :: rest ->
                let y = decode ctx a x (I i :: path) in
                items (ok && y != invalid) (i + 1) (y :: out) rest
          in
          items true 0 [] xs
      | Array _, _ -> mismatch ctx path ty "an array" v
      | Map a, Record (fs, _) ->
          let rec entries ok out = function
            | [] -> if ok then Map (List.rev out) else invalid
            | (k, x) :: rest ->
                count ctx path (String.length k);
                let y = decode ctx a x (K k :: path) in
                entries (ok && y != invalid) ((k, y) :: out) rest
          in
          entries true [] fs
      | Map _, _ -> mismatch ctx path ty "a record (a Map)" v
      | Secret a, _ -> secret ctx a v path
      | Named _, _ -> invalid)

and rejected ctx def x path =
  match def.rule with
  | Some check when ctx.rules ->
      let failed, steps = check x in
      count ctx path steps;
      failed
  | _ -> None

and hosted ctx codecs x path =
  match codecs with
  | [] -> x
  | (id, c) :: rest -> (
      match c.cdecode x with
      | Ok x -> hosted ctx rest x path
      | Error why ->
          error ctx "codec-rejected" path ~detail:id (fun () -> why);
          invalid)

(* An error inside a Secret is one at the secret, which says nothing of what
   is in it (spec §15). *)
and secret ctx a v path =
  if ctx.refuse_secrets then error ctx "cannot-encode" path (fun () -> secret_refused);
  let outer = ctx.hiding in
  ctx.hiding <- true;
  match decode ctx a v path with
  | exception Hidden ->
      ctx.hiding <- outer;
      error ctx "invalid-secret" path (fun () -> "the value of a Secret isn't valid for its type (it isn't shown)");
      invalid
  | x ->
      ctx.hiding <- outer;
      if x == invalid then invalid else Secret { reveal = (fun () -> x) }

and builtin ctx b ty v path =
  match (b, v) with
  | BString, String s -> Str s
  | BString, _ -> mismatch ctx path ty "a string" v
  | BBytes, Bytes s -> Byt s
  | BBytes, _ -> mismatch ctx path ty "a byte string" v
  | BInt k, Number literal ->
      if not (is_whole literal) then begin
        error ctx "not-an-integer" path (fun () ->
            "expected a whole number for " ^ k.iname ^ ", found " ^ Error.quote literal);
        invalid
      end
      else
        let n = if literal = "-0" then "0" else literal in
        let below = match k.lo with Some lo -> compare_int n lo < 0 | None -> false in
        let above = match k.hi with Some hi -> compare_int n hi > 0 | None -> false in
        if below || above then begin
          error ctx "out-of-range" path (fun () -> Printf.sprintf "%s is outside the range of %s" (Error.quote n) k.iname);
          invalid
        end
        else begin
          if n != literal then ctx.differs <- true;
          Int n
        end
  | BInt _, _ -> mismatch ctx path ty "a number" v
  | BFloat64, _ -> float ctx ~is32:false ty v path
  | BFloat32, _ -> float ctx ~is32:true ty v path
  | BDecimal, Number n -> Dec n
  | BDecimal, _ -> mismatch ctx path ty "a number" v
  | BAny, _ -> Any v
  | BTime (tag, rule), Variant (t, [ String s ], _) when t = tag -> (
      let failed, steps = rule (Case (tag, [ Str s ], false)) in
      count ctx path (1 + String.length s + steps);
      match failed with
      | None -> Time (tag, s)
      | Some why ->
          error ctx "invalid-time" (I 0 :: path) (fun () -> Printf.sprintf "not a %s: %s" tag why);
          invalid)
  | BTime (tag, _), _ -> mismatch ctx path ty (Printf.sprintf "%s(\"…\")" tag) v

and float ctx ~is32 ty v path =
  match v with
  | Number n -> (
      match if is32 then Floats.to_float32 n else Floats.to_float64 n with
      | Floats.Finite x ->
          if ctx.encoding && Decoded.float_text x ~is32 <> n then ctx.differs <- true;
          Float (x, is32)
      | Floats.Overflow ->
          error ctx "out-of-range" path (fun () ->
              Printf.sprintf "%s is too large for %s" (Error.quote n) (if is32 then "Float32" else "Float64"));
          invalid)
  | Variant ("NaN", [], _) -> Float (Float.nan, is32)
  | Variant ("Infinity", [], _) -> Float (Float.infinity, is32)
  | Variant ("NegInfinity", [], _) -> Float (Float.neg_infinity, is32)
  | _ -> mismatch ctx path ty "a number, NaN, Infinity or NegInfinity" v

and record ctx (r : record) fs path =
  let ok = ref true and required = ref 0 in
  (* [at]: the place after that of the last field found *)
  let rec entries at out = function
    | [] -> List.rev out
    | (k, x) :: rest ->
        count ctx path (String.length k);
        let i = field r ~hint:at k in
        if i >= 0 then begin
          let f = r.fields.(i) in
          if not f.optional then incr required;
          let here = K k :: path in
          if Option.is_some f.fdeprecated then hint ctx "deprecated" (fun () -> here);
          let y = decode ctx f.fty x here in
          if y == invalid then ok := false;
          entries (i + 1) ((k, y) :: out) rest
        end
        else begin
          if r.closed then begin
            error ctx "unknown-field" (K k :: path) (fun () -> "a field the closed record doesn't list: " ^ Error.quote k);
            ok := false
          end
          else begin
            ctx.differs <- true;
            hint ctx "unlisted-field" (fun () -> K k :: path)
          end;
          entries at out rest
        end
  in
  let out = entries 0 [] fs in
  (* a record's keys are distinct (spec §1): it lacks a field only when fewer
     required ones were found than the type has *)
  if !required < r.required then begin
    ok := false;
    missing ctx r fs (r.required - !required) path
  end;
  if !ok then Rec out else invalid

(* The [n] required fields that [fs] lacks, each an error. *)
and missing ctx (r : record) fs n path =
  if ctx.hiding then raise_notrace Hidden;
  let present = Keys.create () in
  List.iter (fun (k, _) -> ignore (Keys.add present k)) fs;
  let rec go i n =
    if n > 0 then begin
      let f = r.fields.(i) in
      let lacks = (not f.optional) && not (Keys.mem present f.key.text) in
      if lacks then error ctx "missing-field" path (fun () -> "the record has no field " ^ Error.quote f.key.text);
      go (i + 1) (if lacks then n - 1 else n)
    end
  in
  go 0 n

and variant ctx ty (x : variant) tag args path =
  match case x tag with
  | None when x.vclosed ->
      error ctx "unknown-tag" path (fun () ->
          if ty.secret_inside then "the tag of the variant isn't one of its type's (it isn't shown)"
          else "a tag the closed variant doesn't list: " ^ Error.quote tag);
      invalid
  | None ->
      (* `< >` lists no tags: any tag is meant, so there is nothing to hint. *)
      if Array.length x.cases > 0 then hint ctx "unlisted-tag" (fun () -> path);
      Unknown (tag, args)
  | Some c -> (
      if Option.is_some c.cdeprecated then hint ctx "deprecated" (fun () -> path);
      let wrong what =
        error ctx "wrong-payload" path (fun () ->
            if ty.secret_inside then "the payload of the variant isn't that of its tag (it isn't shown)"
            else Printf.sprintf "the tag %s takes %s" (Error.quote tag) (what ()));
        invalid
      in
      match (c.payload, args) with
      | Nothing, [] -> Case (tag, [], false)
      | Nothing, _ -> wrong (fun () -> "no payload")
      | Fields a, [ (Record _ as r) ] ->
          let y = decode ctx a r path in
          if y == invalid then invalid else Case (tag, [ y ], true)
      | Fields _, _ -> wrong (fun () -> "one record")
      | Args types, _ ->
          let n = Array.length types in
          if List.compare_length_with args n <> 0 then
            wrong (fun () -> if n = 1 then "1 argument" else Printf.sprintf "%d arguments" n)
          else
            let out = List.mapi (fun i x -> decode ctx types.(i) x (I i :: path)) args in
            if List.memq invalid out then invalid else Case (tag, out, false))

(* ── the type a value is decoded with ── *)

(* The type of a value of [d], for a stream of its items; `wrong-arity` for
   one that has parameters. *)
let item_type (d : def) : (ty, error) result =
  match d.own with
  | Some i -> Ok (if d.is_stream then i.body else { tid = -1; shape = Named i; secret_inside = false })
  | None ->
      Error
        {
          code = "wrong-arity";
          path = "$";
          message = Printf.sprintf "%s has parameters: only a type without parameters describes a value" (Error.quote d.name);
          detail = None;
        }

(* Decodes the value [v] at [path] in the context, which keeps its issues. A
   value deeper than the depth limit, built or parsed with a larger one, is
   refused before anything is looked at. *)
let value ctx (limits : Limits.t) ty v path =
  ctx.root <- v;
  ctx.steps <- 0;
  ctx.most <- steps_once + (8 * Value.length v);
  ctx.counted <- false;
  if Value.depth v > limits.max_depth then begin
    error ctx "nesting-too-deep" path (fun () -> Printf.sprintf "nested deeper than %d levels" limits.max_depth);
    None
  end
  else
    let x = decode ctx ty v path in
    if x == invalid then None else Some x

let first_error ctx = List.find_map (function Err e -> Some e | _ -> None) ctx.issues

(* Decode one value as a definition's type (an item's type, for a stream),
   stopping at the first error. *)
let decode_value ?cfg ?(limits = Limits.default) ?rules ?(path = []) (d : def) (v : Value.t) : (t, error) result =
  match item_type d with
  | Error e -> Error e
  | Ok ty -> (
      let ctx = context ?cfg ?rules ~first:true ~hints:false ~cut:false () in
      match value ctx limits ty v path with
      | Some x -> Ok x
      | None | (exception Stop) ->
          Error
            (Option.value (first_error ctx)
               ~default:{ code = "type-mismatch"; path = path_string path; message = "not decoded"; detail = None }))

(* ── encoding (spec §15) ── *)

module Encoding : sig
  val encode : ?cfg:config -> ?reveal_secrets:bool -> ?limits:Limits.t -> ?path:step list -> def -> t -> Value.t
end = struct
  exception Unwritable of { code : string; at : step list; message : string }

  (* The value a tree is written as, checked as the constructors of [Value]
     check what they build, with [limits], and not yet against a type. The tree
     is the program's: it may share parts (a DAG), hold itself or hold what is no
     haus value, so the characters are counted as they are written, and more than
     the text limit is `text-too-long` at the value given. *)
  let write ~reveal_secrets ~(limits : Limits.t) ~path (x : t) : Value.t =
    let failed code p message = raise (Unwritable { code; at = p; message }) in
    let most = limits.max_text_length - 2 in
    let too_long () =
      failed "text-too-long" path (Printf.sprintf "written out, the value would be longer than %d characters" limits.max_text_length)
    in
    (* the characters written so far, or a few less: it ends the writing of a
       tree that is written longer than it is *)
    let written = ref 0 in
    let count n =
      written := !written + n;
      if !written > most then too_long ()
    in
    let too_deep () = failed "nesting-too-deep" path (Printf.sprintf "the value would be nested deeper than %d levels" limits.max_depth) in
    (* a scalar built by a constructor, whose errors are at [p] *)
    let scalar p (build : ?limits:Limits.t -> string -> Value.t) text =
      match build ~limits text with
      | v -> count (Value.length v); v
      | exception Error.Haus_error e -> failed e.code (if e.code = "text-too-long" then path else p) e.message
    in
    let tag p t =
      if not (Value.is_tag t) then failed "invalid-tag" p ("not a tag: " ^ Error.quote t);
      count (String.length t)
    in
    (* a raw value, which may have been built with larger limits *)
    let raw p v =
      count (Value.length v);
      let rec numbers = function
        | [] -> ()
        | [] :: rest -> numbers rest
        | ((v : Value.t) :: more) :: rest -> (
            match v with
            | Number n ->
                if String.length n > limits.max_number_length then
                  failed "number-too-long" p (Printf.sprintf "a number literal longer than %d characters" limits.max_number_length);
                if Number.exponent_exceeds (Number.exponent_of_normalized n) limits.max_exponent then
                  failed "exponent-too-large" p (Printf.sprintf "an exponent larger than %d" limits.max_exponent);
                numbers (more :: rest)
            | Array (xs, _) | Variant (_, xs, _) -> numbers (xs :: more :: rest)
            | Record (fs, _) -> numbers (List.map snd fs :: more :: rest)
            | String _ | Bytes _ -> numbers (more :: rest))
      in
      numbers [ [ v ] ];
      v
    in
    let keys p fields =
      let seen = Keys.create () in
      List.iter
        (fun (k, _) ->
          if not (Utf8.is_valid k) then failed "cannot-encode" p "a key that isn't valid UTF-8";
          if not (Keys.add seen k) then failed "duplicate-key" p ("the key " ^ Error.quote k ^ " twice");
          count (Escape.key_length k + 2))
        fields
    in
    (* [depth]: the parts of the tree around [y], at most two for a level of the
       value. It bounds the recursion; the depth of the value is looked at when
       it is written. *)
    let rec enc depth p y =
      if depth > (2 * limits.max_depth) + 1 then too_deep ();
      match y with
      | Hosted (_, y) -> enc_wrapped depth p y 0
      | Secret _ -> enc_wrapped depth p y 0
      | Int s -> (
          match scalar p Value.number s with
          | Number n as v when is_whole n -> v
          | _ -> failed "cannot-encode" p ("not a whole number: " ^ Error.quote s))
      | Dec s -> scalar p Value.number s
      | Float (x, is32) ->
          let text = Decoded.float_text x ~is32 in
          if Float.is_finite x then scalar p Value.number text
          else begin
            count (String.length text);
            Value.Unsafe.variant text []
          end
      | Str s ->
          let n = if Utf8.is_valid s then Escape.string_length s else max_int in
          if n > most then scalar p Value.string s
          else begin
            count n;
            Value.Unsafe.string s
          end
      | Byt s -> scalar p Value.bytes s
      | Arr l ->
          count 2;
          Value.Unsafe.array (items depth p l)
      | Map l | Rec l ->
          count 1;
          keys p l;
          Value.Unsafe.record (List.map (fun (k, y) -> (k, enc (depth + 1) (K k :: p) y)) l)
      | Case (t, [], _) ->
          tag p t;
          Value.Unsafe.variant t []
      | Case (t, [ y ], true) ->
          tag p t;
          Value.Unsafe.variant t [ enc (depth + 1) p y ]
      | Case (t, l, _) ->
          tag p t;
          Value.Unsafe.variant t (items depth p l)
      | Unknown (t, args) ->
          if not (Value.is_tag t) then failed "invalid-tag" p ("not a tag: " ^ Error.quote t);
          raw p (Value.Unsafe.variant t args)
      | Any v -> raw p v
      | Time (t, s) ->
          tag p t;
          count 2;
          Value.Unsafe.variant t [ scalar (I 0 :: p) Value.string s ]
    and items depth p l =
      List.mapi
        (fun i y ->
          if i > 0 then count 1;
          enc (depth + 1) (I i :: p) y)
        l
    (* a Secret, or what a codec made, around a value: [n] of them so far *)
    and enc_wrapped depth p y n =
      if n > limits.max_depth + 128 then too_deep ();
      match y with
      | Hosted (_, y) -> enc_wrapped depth p y (n + 1)
      | Secret s ->
          if not reveal_secrets then failed "cannot-encode" p secret_refused;
          (* an error inside is one at the secret, which says nothing of it *)
          (match enc_wrapped depth p (reveal s) (n + 1) with
          | v -> v
          | exception Unwritable e when e.code <> "text-too-long" && e.code <> "nesting-too-deep" ->
              failed "invalid-secret" p "the value of a Secret can't be written (it isn't shown)")
      | y -> enc depth p y
    in
    let v = enc 0 path x in
    (* as the value written has them, raw parts included *)
    if Value.length v > most then too_long ();
    if Value.depth v > limits.max_depth then too_deep ();
    v

  (* What an error of [write] may say of the part of [x] that the steps lead to,
     from [at] on. The value of a Secret may stand there without being held in
     one, or a wrong value where the type holds a secret: then the error is at
     that place, and shows nothing of the value (spec §15, "Secrets"). *)
  type shown = All | Kind of step list | Nothing of step list

  let rec shown (ty : ty) (x : t) at steps =
    let ty = resolve ty in
    let here () = if ty.secret_inside then Kind at else All in
    match (ty.shape, x, steps) with
    | Secret _, _, _ -> Nothing at
    | _, Hosted (_, x), _ -> shown ty x at steps
    | Array a, Arr l, (I i as s) :: rest -> shown a (List.nth l i) (s :: at) rest
    | Map a, (Map l | Rec l), (K k as s) :: rest -> shown a (List.assoc k l) (s :: at) rest
    | Record r, (Rec l | Map l), (K k as s) :: rest ->
        let i = field r ~hint:0 k in
        if i < 0 then here () else shown r.fields.(i).fty (List.assoc k l) (s :: at) rest
    | Variant v, Case (tag, args, _), _ -> (
        match (case v tag, args, steps) with
        | Some { payload = Fields a; _ }, [ ((Rec _ | Map _) as y) ], K _ :: _ -> shown a y at steps
        | Some { payload = Args types; _ }, _, (I i as s) :: rest when i < Array.length types ->
            shown types.(i) (List.nth args i) (s :: at) rest
        | _ -> here ())
    | _ -> here ()

  (* The error of a tree that can't be written, for a value of [ty] at [path]. *)
  let unwritable ~reveal_secrets ty x ~path code at message =
    let fail code at message = { code; path = path_string at; message; detail = None } in
    let below = List.filteri (fun i _ -> i < List.length at - List.length path) at in
    match code with
    | "text-too-long" | "nesting-too-deep" -> fail code at message
    | _ -> (
        match shown ty x path (List.rev below) with
        | All -> fail code at message
        | Kind at -> fail code at "the value can't be written (it isn't shown)"
        | Nothing at when reveal_secrets -> fail "invalid-secret" at "the value of a Secret can't be written (it isn't shown)"
        | Nothing at -> fail "cannot-encode" at secret_refused)

  (* The error of a value that decoding refuses, as an encoder gives it. *)
  let as_encoded e =
    match e.code with
    | "cannot-encode" | "nesting-too-deep" -> e
    | "invalid-secret" -> { e with message = "the value of a Secret can't be written with its type (it isn't shown)" }
    | code ->
        let code = if code = "unknown-field" then code else "cannot-encode" in
        { e with code; message = "the value can't be written with this type: " ^ e.message }

  (* Encodes a decoded tree with the type [d] (an item's type, for a stream):
     the value it is written as, which the type accepts, with its rules and, for
     the codecs of [cfg], theirs. Raises [Failed].

     The tree is written, and the value decoded, so that encoding checks what
     decoding does, in its order. What decoding drops or spells in another way
     (a field an open record doesn't list, a float) is only in a tree built in
     code: then the value is what the decoded one is written as. *)
  let encode ?cfg ?(reveal_secrets = false) ?(limits = Limits.default) ?(path = []) (d : def) (x : t) : Value.t =
    let ty = match item_type d with Ok ty -> ty | Error e -> raise (Failed e) in
    let write ~reveal_secrets x =
      try write ~reveal_secrets ~limits ~path x
      with Unwritable { code; at; message } -> raise (Failed (unwritable ~reveal_secrets ty x ~path code at message))
    in
    let v = write ~reveal_secrets x in
    let ctx = context ?cfg ~encoding:true ~refuse_secrets:(not reveal_secrets) ~first:true ~hints:false ~cut:false () in
    match value ctx limits ty v path with
    | Some x -> if ctx.differs then write ~reveal_secrets:true x else v
    | None | (exception Stop) -> raise (Failed (as_encoded (Option.get (first_error ctx))))
end

include Encoding

(* The places of the secrets in a decoded tree, long keys cut. *)
let secrets ?(path = []) (x : t) : string list =
  let rec go found = function
    | [] -> List.rev found
    | (path, x) :: rest -> (
        let items l = List.mapi (fun i y -> (I i :: path, y)) l in
        match x with
        | Secret _ -> go (path_string ~cut:true path :: found) rest
        | Arr l | Case (_, l, false) -> go found (items l @ rest)
        | Map l | Rec l -> go found (List.map (fun (k, y) -> (K k :: path, y)) l @ rest)
        | Case (_, l, true) -> go found (List.map (fun y -> (path, y)) l @ rest)
        | Hosted (_, y) -> go found ((path, y) :: rest)
        | Int _ | Float _ | Dec _ | Str _ | Byt _ | Unknown _ | Any _ | Time _ -> go found rest)
  in
  go [] [ (path, x) ]

(* ── texts: a document, or a stream item by item (spec §6, §15) ── *)

(* Decodes one value after the other in a context, with [each] for those that
   are valid, and gives the issues in their order. A mistake in the text is
   raised by [values] after the values before it, and ends the reading. *)
let read ctx limits ty (values : Value.t Seq.t) ~path (each : int -> t -> unit) : issue list =
  let rec go i values =
    match values () with
    | exception Error.Haus_error e -> ctx.issues <- Syntax e :: ctx.issues
    | Seq.Nil -> ()
    | Seq.Cons (v, rest) -> (
        match value ctx limits ty v (path i) with
        | decoded ->
            Option.iter (each i) decoded;
            go (i + 1) rest
        | exception Stop -> ())
  in
  go 0 values;
  if ctx.hints > max_hints then
    ctx.issues <- Stopped (Printf.sprintf "%d more hints not shown" (ctx.hints - max_hints)) :: ctx.issues;
  List.rev ctx.issues

(* Reads a stream whose text comes in [pieces] in bounded memory: each value
   is decoded with the type of [d], a stream's with that of its items, before
   the next is read, and given to [each] with its index. [first] stops at the
   first error. [cut]: long keys are cut in paths, as in the issues of a check
   (spec §14); without it they are whole, as a decoder gives them. *)
let read_stream ?cfg ?(limits = Limits.default) ?(cut = true) ?strict ~first ~hints (d : def) (pieces : string Seq.t)
    (each : int -> t -> unit) : issue list =
  match item_type d with
  | Error e -> [ Err e ]
  | Ok ty -> read (context ?cfg ~first ~hints ~cut ()) limits ty (Stream.values ~limits ?strict pieces) ~path:(fun i -> [ I i ]) each

(* The same for a text given whole: a stream's items, or the one value of a
   document. *)
let read_text ?cfg ?(limits = Limits.default) ?(cut = true) ~first ~hints (d : def) (text : string) (each : int -> t -> unit) :
    issue list =
  if d.is_stream then read_stream ?cfg ~limits ~cut ~first ~hints d (Stream.pieces_of_string text) each
  else
    match item_type d with
    | Error e -> [ Err e ]
    | Ok ty -> (
        match Parser.parse_all ~limits text with
        | exception Error.Haus_error e -> [ Syntax e ]
        | [ v ] -> read (context ?cfg ~first ~hints ~cut ()) limits ty (Seq.return v) ~path:(fun _ -> []) each
        | _ -> [ Err { code = "not-one-value"; path = "$"; message = "expected exactly one value"; detail = None } ])
