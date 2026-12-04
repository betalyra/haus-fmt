(* Decoding with a schema (spec §15), and checking (§14, "Every error"): a
   haus value and a checked type give a decoded tree, or errors at places.

   The decoded tree ([Decoded.t], re-exported here) is the binding's generic
   result. Each type's rule (rules.md) is checked on it where the type is
   decoded, after its parts and before its codec (§9.1). *)

open Types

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

and secret = Decoded.secret = { reveal : unit -> t }

let reveal = Decoded.reveal

(* ── places (spec §15) ── *)

type step = K of string | I of int

let path_string (rev_steps : step list) =
  let b = Buffer.create 16 in
  Buffer.add_char b '$';
  List.iter
    (function
      | K k ->
          if Value.is_ident k then (Buffer.add_char b '.'; Buffer.add_string b k)
          else (Buffer.add_char b '['; Escape.add_string b k; Buffer.add_char b ']')
      | I i -> Buffer.add_string b (Printf.sprintf "[%d]" i))
    (List.rev rev_steps);
  Buffer.contents b

(* An error with a place; [detail] is the type id and rule of a
   `rule-rejected`, or the type id of a `codec-rejected`. *)
type error = { code : string; path : string; message : string; detail : (string * string option) option }

type issue = Err of error | Hint of string * string | Syntax of Error.t

exception Failed of error

(* ── the program's rules and codecs (spec/packages.md §6, §7; core §13.4) ── *)

type codec = { cdecode : t -> (t, string) result; cencode : t -> t }

type config = {
  rule_of : def -> (t -> string option) option;  (** the rule checked for a type, if any *)
  codec_of : string -> codec option;  (** a codec by type id *)
}

let no_config = { rule_of = (fun _ -> None); codec_of = (fun _ -> None) }

(* The value a rule is handed: free of codecs (spec/packages.md §6). *)
let rec strip (x : t) : t =
  match x with
  | Hosted (_, y) -> strip y
  | Arr l -> Arr (List.map strip l)
  | Map l -> Map (List.map (fun (k, v) -> (k, strip v)) l)
  | Rec l -> Rec (List.map (fun (k, v) -> (k, strip v)) l)
  | Case (tag, l, r) -> Case (tag, List.map strip l, r)
  | _ -> x

(* ── decoding ── *)

type ctx = {
  cfg : config;
  first : bool;  (** stop at the first error *)
  hints_on : bool;
  rules : bool;  (** check the types' rules (off for a rule's examples, rules.md §4.4) *)
  mutable issues : issue list;  (** reversed *)
  mutable errors : int;
}

exception Stop

let error ctx code path message ?detail () =
  let e = { code; path = path_string path; message; detail } in
  ctx.issues <- Err e :: ctx.issues;
  ctx.errors <- ctx.errors + 1;
  if ctx.first then raise Stop

let hint ctx code path = if ctx.hints_on then ctx.issues <- Hint (code, path_string path) :: ctx.issues

let kind (v : Value.t) =
  match v with
  | Value.Number _ -> "a number"
  | Value.String _ -> "a string"
  | Value.Bytes _ -> "a byte string"
  | Value.Array _ -> "an array"
  | Value.Record _ -> "a record"
  | Value.Variant (t, _) -> "the tag " ^ t

let mismatch ctx path what v = error ctx "type-mismatch" path (Printf.sprintf "expected %s, found %s" what (kind v)) ()

(* Is the normalized literal a whole number (spec §15)? *)
let is_whole n =
  let s = if String.length n > 0 && n.[0] = '-' then String.sub n 1 (String.length n - 1) else n in
  String.length s > 0 && String.for_all (fun c -> c >= '0' && c <= '9') s

(* Compare two integers written as decimal digits with an optional '-'. *)
let compare_int a b =
  let neg s = String.length s > 0 && s.[0] = '-' in
  let mag s = if neg s then String.sub s 1 (String.length s - 1) else s in
  let cmp_mag x y = if String.length x <> String.length y then compare (String.length x) (String.length y) else compare x y in
  match (neg a, neg b) with
  | false, false -> cmp_mag (mag a) (mag b)
  | true, true -> cmp_mag (mag b) (mag a)
  | true, false -> -1
  | false, true -> 1

let rec decode ctx (e : rexpr) (env : env) (v : Value.t) (path : step list) : t option =
  match e with
  | Par i -> decode ctx env.(i).ce env.(i).cenv v path
  | Ref (d, args) -> (
      let env' = Array.of_list (List.map (fun a -> { ce = a; cenv = env }) args) in
      match decode ctx d.body env' v path with
      | None -> None
      | Some x -> (
          (* the type's rule, then the program's package rule, then its codec
             (rules.md §9.1) *)
          let lang_ok =
            match d.lang_rule with
            | Some check when ctx.rules -> (
                match check x with
                | None -> true
                | Some message ->
                    error ctx "rule-rejected" path message ~detail:(d.id, None) ();
                    false)
            | _ -> true
          in
          let ok =
            lang_ok
            &&
            match ctx.cfg.rule_of d with
            | None -> true
            | Some check -> (
                match check (strip x) with
                | None -> true
                | Some reason ->
                    error ctx "rule-rejected" path reason ~detail:(d.id, d.rule) ();
                    false)
          in
          if not ok then None
          else
            match ctx.cfg.codec_of d.id with
            | None -> Some x
            | Some c -> (
                match c.cdecode x with
                | Ok h -> Some h
                | Error why ->
                    error ctx "codec-rejected" path why ~detail:(d.id, None) ();
                    None)))
  | Builtin (b, args) -> builtin ctx b args env v path
  | Rec r -> (
      match v with
      | Value.Record fs -> record ctx r env fs path
      | _ -> mismatch ctx path "a record" v; None)
  | Var var -> (
      match v with
      | Value.Variant (tag, args) -> variant ctx var env tag args path
      | _ -> mismatch ctx path "a variant" v; None)

and builtin ctx b args env v path =
  match (b, args) with
  | BString, _ -> (match v with Value.String s -> Some (Str s) | _ -> mismatch ctx path "a string" v; None)
  | BBytes, _ -> (match v with Value.Bytes s -> Some (Byt s) | _ -> mismatch ctx path "a byte string" v; None)
  | BInt k, _ -> (
      match v with
      | Value.Number n ->
          if not (is_whole n) then (error ctx "not-an-integer" path ("expected a whole number for " ^ k.iname ^ ", found " ^ Error.quote n) (); None)
          else
            let n = if n = "-0" then "0" else n in
            let below = match k.lo with Some lo -> compare_int n lo < 0 | None -> false in
            let above = match k.hi with Some hi -> compare_int n hi > 0 | None -> false in
            if below || above then (error ctx "out-of-range" path (Printf.sprintf "%s is outside the range of %s" (Error.quote n) k.iname) (); None)
            else Some (Int n)
      | _ -> mismatch ctx path "a number" v; None)
  | (BFloat64 | BFloat32), _ -> (
      let is32 = b = BFloat32 in
      match v with
      | Value.Number n -> (
          match if is32 then Floats.to_float32 n else Floats.to_float64 n with
          | Floats.Finite x -> Some (Float (x, is32))
          | Floats.Overflow ->
              error ctx "out-of-range" path (Printf.sprintf "%s is too large for %s" (Error.quote n) (if is32 then "Float32" else "Float64")) ();
              None)
      | Value.Variant ("NaN", []) -> Some (Float (Float.nan, is32))
      | Value.Variant ("Infinity", []) -> Some (Float (Float.infinity, is32))
      | Value.Variant ("NegInfinity", []) -> Some (Float (Float.neg_infinity, is32))
      | _ -> mismatch ctx path "a number, NaN, Infinity or NegInfinity" v; None)
  | BDecimal, _ -> (match v with Value.Number n -> Some (Dec n) | _ -> mismatch ctx path "a number" v; None)
  | BAny, _ -> Some (Any v)
  | BArray, [ a ] -> (
      match v with
      | Value.Array xs ->
          let ok = ref true in
          let out = List.mapi (fun i x -> match decode ctx a env x (I i :: path) with Some y -> y | None -> ok := false; Int "0") xs in
          if !ok then Some (Arr out) else None
      | _ -> mismatch ctx path "an array" v; None)
  | BMap, [ a ] -> (
      match v with
      | Value.Record fs ->
          let ok = ref true in
          let out = List.map (fun (k, x) -> (k, match decode ctx a env x (K k :: path) with Some y -> y | None -> ok := false; Int "0")) fs in
          if !ok then Some (Map out) else None
      | _ -> mismatch ctx path "a record (a Map)" v; None)
  | BSecret, [ a ] -> (
      let sub = { cfg = ctx.cfg; first = true; hints_on = false; rules = ctx.rules; issues = []; errors = 0 } in
      match (try decode sub a env v path with Stop -> None) with
      | Some x when sub.errors = 0 -> Some (Secret { reveal = (fun () -> x) })
      | _ ->
          error ctx "invalid-secret" path "the value of a Secret isn't valid for its type (it isn't shown)" ();
          None)
  | BTime tag, _ -> (
      match v with
      | Value.Variant (t, [ Value.String s ]) when t = tag -> (
          match Time_rule.check tag s with
          | None -> Some (Time (tag, s))
          | Some why -> error ctx "invalid-time" (I 0 :: path) (Printf.sprintf "not a %s: %s" tag why) (); None)
      | _ -> mismatch ctx path (Printf.sprintf "%s(\"…\")" tag) v; None)
  | (BArray | BMap | BSecret | BStream), _ -> mismatch ctx path "a value (a Stream is a whole file)" v; None

and record ctx (r : rrec) env fs path =
  let flat = flat_fields r env in
  let table = Hashtbl.create (List.length flat) in
  List.iter (fun ((f : rfield), fenv) -> Hashtbl.replace table f.key (f, fenv)) flat;
  let ok = ref true in
  let present = Hashtbl.create (List.length fs) in
  let out =
    List.filter_map
      (fun (k, x) ->
        Hashtbl.replace present k ();
        match Hashtbl.find_opt table k with
        | Some (f, fenv) -> (
            if f.fdep then hint ctx "deprecated" (K k :: path);
            match decode ctx f.fty fenv x (K k :: path) with
            | Some y -> Some (k, y)
            | None -> ok := false; None)
        | None ->
            if r.rclosed then (error ctx "unknown-field" (K k :: path) ("a field the closed record doesn't list: " ^ Error.quote k) (); ok := false)
            else hint ctx "unlisted-field" (K k :: path);
            None)
      fs
  in
  List.iter
    (fun ((f : rfield), _) ->
      if (not f.opt) && not (Hashtbl.mem present f.key) then begin
        error ctx "missing-field" path ("the record has no field " ^ Error.quote f.key) ();
        ok := false
      end)
    flat;
  if !ok then Some (Rec out) else None

and variant ctx (var : rvar) env tag args path =
  match List.find_opt (fun ((c : rcase), _) -> c.tag = tag) (flat_cases var env) with
  | None ->
      if var.vclosed then (error ctx "unknown-tag" path ("a tag the closed variant doesn't list: " ^ tag) (); None)
      else (hint ctx "unlisted-tag" path; Some (Unknown (tag, args)))
  | Some (c, cenv) -> (
      if c.cdep then hint ctx "deprecated" path;
      let wrong what = error ctx "wrong-payload" path (Printf.sprintf "the tag %s takes %s" tag what) (); None in
      match (c.cargs, args) with
      | [], [] -> Some (Case (tag, [], false))
      | [], _ -> wrong "no payload"
      | [ a ], [ (Value.Record _ as r) ] when c.record_case -> (
          match decode ctx a cenv r path with Some y -> Some (Case (tag, [ y ], true)) | None -> None)
      | [ _ ], _ when c.record_case -> wrong "one record"
      | ts, _ ->
          if List.length ts <> List.length args then wrong (Printf.sprintf "%d argument%s" (List.length ts) (if List.length ts = 1 then "" else "s"))
          else
            let ok = ref true in
            let out =
              List.mapi
                (fun i (t, x) -> match decode ctx t cenv x (I i :: path) with Some y -> y | None -> ok := false; Int "0")
                (List.combine ts args)
            in
            if !ok then Some (Case (tag, out, false)) else None)

(* ── the type a value is decoded with ── *)

let item_type (d : def) : rexpr =
  match d.body with Builtin (BStream, [ a ]) -> a | _ -> Ref (d, [])

let run ?(cfg = no_config) ?(rules = true) ~first ~hints (f : ctx -> 'a) : 'a option * issue list =
  let ctx = { cfg; first; hints_on = hints; rules; issues = []; errors = 0 } in
  let r = try Some (f ctx) with Stop -> None in
  (r, List.rev ctx.issues)

let first_error issues = List.find_map (function Err e -> Some e | _ -> None) issues

(* Decode one value as a definition's type (an item's type, for a stream),
   stopping at the first error. *)
let decode_value ?cfg ?rules ?(path = []) (d : def) (v : Value.t) : (t, error) result =
  match run ?cfg ?rules ~first:true ~hints:false (fun ctx -> decode ctx (item_type d) empty_env v path) with
  | Some (Some x), _ -> Ok x
  | _, issues -> (
      match first_error issues with
      | Some e -> Error e
      | None -> Error { code = "type-mismatch"; path = "$"; message = "not decoded"; detail = None })

(* ── encoding (spec §15) ── *)

let rec encode ?(reveal_secrets = false) ?(path = []) (x : t) : Value.t =
  let enc p y = encode ~reveal_secrets ~path:p y in
  match x with
  | Int s -> Value.Unsafe.number s
  | Float (f, is32) ->
      if Float.is_nan f then Value.Unsafe.variant "NaN" []
      else if f = Float.infinity then Value.Unsafe.variant "Infinity" []
      else if f = Float.neg_infinity then Value.Unsafe.variant "NegInfinity" []
      else Value.Unsafe.number (if is32 then Floats.write32 f else Floats.write64 f)
  | Dec s -> Value.Unsafe.number s
  | Str s -> Value.Unsafe.string s
  | Byt s -> Value.Unsafe.bytes s
  | Arr l -> Value.Unsafe.array (List.mapi (fun i y -> enc (I i :: path) y) l)
  | Map l | Rec l -> Value.Unsafe.record (List.map (fun (k, y) -> (k, enc (K k :: path) y)) l)
  | Case (tag, l, true) -> Value.Unsafe.variant tag (List.map (enc path) l)
  | Case (tag, l, false) -> Value.Unsafe.variant tag (List.mapi (fun i y -> enc (I i :: path) y) l)
  | Unknown (tag, args) -> Value.Unsafe.variant tag args
  | Any v -> v
  | Time (tag, s) -> Value.Unsafe.variant tag [ Value.Unsafe.string s ]
  | Hosted (_, y) -> enc path y
  | Secret s ->
      if reveal_secrets then enc path (reveal s)
      else
        raise
          (Failed
             { code = "cannot-encode"; path = path_string path; message = "a Secret is written only with revealSecrets"; detail = None })

(* The places of the secrets in a decoded tree. *)
let rec secrets ?(path = []) (x : t) : string list =
  match x with
  | Secret _ -> [ path_string path ]
  | Arr l -> List.concat (List.mapi (fun i y -> secrets ~path:(I i :: path) y) l)
  | Map l | Rec l -> List.concat_map (fun (k, y) -> secrets ~path:(K k :: path) y) l
  | Case (_, l, true) -> List.concat_map (secrets ~path) l
  | Case (_, l, false) -> List.concat (List.mapi (fun i y -> secrets ~path:(I i :: path) y) l)
  | Hosted (_, y) -> secrets ~path y
  | _ -> []

(* ── texts: a document, or a stream item by item (spec §6, §15) ── *)

let not_one = { code = "not-one-value"; path = "$"; message = "expected exactly one value"; detail = None }

(* Read [text] for [d]: a Stream's items one at a time, each decoded (or
   checked) before the next is read, through [each]; any other type's one
   value. Returns the issues; a syntax or limit error ends the reading. *)
let read_text ?cfg ~first ~hints (d : def) (text : string) (each : int -> t -> unit) : issue list =
  let issues = ref [] in
  let stopped = ref false in
  let add l = issues := List.rev_append l !issues; if first && List.exists (function Err _ | Syntax _ -> true | Hint _ -> false) l then stopped := true in
  let one i v =
    let r, l = run ?cfg ~first ~hints (fun ctx -> decode ctx (item_type d) empty_env v (if d.is_stream then [ I i ] else [])) in
    add l;
    match r with Some (Some x) when not (List.exists (function Err _ -> true | _ -> false) l) -> each i x | _ -> ()
  in
  if d.is_stream then begin
    (* items, one byte of text at a time *)
    let r = Stream.create () in
    let idx = ref 0 in
    let feed vs = List.iter (fun v -> if not !stopped then (one !idx v; incr idx)) vs in
    (try
       let n = String.length text in
       let pos = ref 0 in
       while (not !stopped) && !pos < n do
         feed (Stream.push r (String.sub text !pos 1));
         incr pos
       done;
       if not !stopped then feed (Stream.finish r)
     with Error.Haus_error e -> add [ Syntax e ])
  end
  else begin
    match Parser.parse_all text with
    | exception Error.Haus_error e -> add [ Syntax e ]
    | [ v ] -> one 0 v
    | _ -> add [ Err not_one ]
  end;
  List.rev !issues
