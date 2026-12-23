(* Decoding with a schema (spec §15), and checking (§14, "Every error"): a
   haus value and a checked type give a decoded tree, or errors at places.

   The decoded tree ([Decoded.t], re-exported here) is the binding's generic
   result. Each type's rule (rules.md) is checked on it where the type is
   decoded, after its parts and before its codec (§9.1).

   The work is linear in the value (spec §7, "Work"; §9.8): each value is
   visited once, a record's fields and a variant's cases are found in tables
   made once per type ([Types.record_table], [Types.variant_table]), and a
   work budget of 16 steps per value of the input guards the decoder. *)

open Types
module SSet = Set.Make (String)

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

(* An error with a place; [detail] is the type id of a `rule-rejected` or a
   `codec-rejected`. *)
type error = { code : string; path : string; message : string; detail : string option }

(* [Stopped]: the check stopped reporting errors or hints at its cap (spec
   §14, "Every error"), with what it says about it. *)
type issue = Err of error | Hint of string * string | Syntax of Error.t | Stopped of string

exception Failed of error

(* The caps of a check that reports every error (spec §14): 100 errors for
   the whole check, a stream's items together, after which it stops; 100
   hints, after which it counts the others without reporting them. So a
   hostile input costs bounded work in messages: a path is built only for an
   issue reported. *)
let max_errors = 100
let max_hints = 100

(* The work budget of one decode (spec §9.8): steps per value of the input. *)
let steps_per_value = 16

(* ── the program's codecs (core §13.4, spec/packages.md §7): they choose
   host types, after the schema's check, and carry no rules ── *)

type codec = { cdecode : t -> (t, string) result; cencode : t -> t }

type config = { codec_of : string -> codec option  (** a codec by type id *) }

let no_config = { codec_of = (fun _ -> None) }

(* ── decoding ── *)

type ctx = {
  cfg : config;
  first : bool;  (** stop at the first error *)
  hints_on : bool;
  rules : bool;  (** check the types' rules (off for a rule's examples, rules.md §4.4) *)
  mutable issues : issue list;  (** reversed *)
  mutable errors : int;
  mutable hints : int;  (** hints found, reported or not *)
  steps : int ref;  (** shared with the decode of a Secret's content *)
  budget : int ref;
}

exception Stop

let error ctx code path message ?detail () =
  let e = { code; path = path_string path; message; detail } in
  ctx.issues <- Err e :: ctx.issues;
  ctx.errors <- ctx.errors + 1;
  if ctx.first then raise Stop;
  if ctx.errors >= max_errors then begin
    ctx.issues <- Stopped (Printf.sprintf "the check stopped after %d errors" max_errors) :: ctx.issues;
    raise Stop
  end

let hint ctx code path =
  if ctx.hints_on then begin
    if ctx.hints < max_hints then ctx.issues <- Hint (code, path_string path) :: ctx.issues;
    ctx.hints <- ctx.hints + 1
  end

let budget_error () = { code = "step-budget"; path = "$"; message = "the decode took more steps than its input justifies"; detail = None }

(* One step of the decode: a value visited at its own level. *)
let step ctx =
  incr ctx.steps;
  if !(ctx.steps) > !(ctx.budget) then raise (Failed (budget_error ()))

let kind (v : Value.t) =
  match v with
  | Value.Number _ -> "a number"
  | Value.String _ -> "a string"
  | Value.Bytes _ -> "a byte string"
  | Value.Array _ -> "an array"
  | Value.Record _ -> "a record"
  | Value.Variant (t, _, _) -> "the tag " ^ Error.quote t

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
          (* the type's rule, then its codec (rules.md §9.1) *)
          let ok =
            match d.lang_rule with
            | Some check when ctx.rules -> (
                match check x with
                | None -> true
                | Some message ->
                    error ctx "rule-rejected" path message ~detail:d.id ();
                    false)
            | _ -> true
          in
          if not ok then None
          else
            match ctx.cfg.codec_of d.id with
            | None -> Some x
            | Some c -> (
                match c.cdecode x with
                | Ok h -> Some h
                | Error why ->
                    error ctx "codec-rejected" path why ~detail:d.id ();
                    None)))
  | Builtin (b, args) -> step ctx; builtin ctx b args env v path
  | Rec r -> (
      step ctx;
      match v with
      | Value.Record (fs, _) -> record ctx r env fs path
      | _ -> mismatch ctx path "a record" v; None)
  | Var var -> (
      step ctx;
      match v with
      | Value.Variant (tag, args, _) -> variant ctx var env tag args path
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
      | Value.Variant ("NaN", [], _) -> Some (Float (Float.nan, is32))
      | Value.Variant ("Infinity", [], _) -> Some (Float (Float.infinity, is32))
      | Value.Variant ("NegInfinity", [], _) -> Some (Float (Float.neg_infinity, is32))
      | _ -> mismatch ctx path "a number, NaN, Infinity or NegInfinity" v; None)
  | BDecimal, _ -> (match v with Value.Number n -> Some (Dec n) | _ -> mismatch ctx path "a number" v; None)
  | BAny, _ -> Some (Any v)
  | BArray, [ a ] -> (
      match v with
      | Value.Array (xs, _) ->
          let ok = ref true in
          let out = List.mapi (fun i x -> match decode ctx a env x (I i :: path) with Some y -> y | None -> ok := false; Int "0") xs in
          if !ok then Some (Arr out) else None
      | _ -> mismatch ctx path "an array" v; None)
  | BMap, [ a ] -> (
      match v with
      | Value.Record (fs, _) ->
          let ok = ref true in
          let out = List.map (fun (k, x) -> (k, match decode ctx a env x (K k :: path) with Some y -> y | None -> ok := false; Int "0")) fs in
          if !ok then Some (Map out) else None
      | _ -> mismatch ctx path "a record (a Map)" v; None)
  | BSecret, [ a ] -> (
      let sub = { ctx with first = true; hints_on = false; issues = []; errors = 0; hints = 0 } in
      match (try decode sub a env v path with Stop -> None) with
      | Some x when sub.errors = 0 -> Some (Secret { reveal = (fun () -> x) })
      | _ ->
          error ctx "invalid-secret" path "the value of a Secret isn't valid for its type (it isn't shown)" ();
          None)
  | BTime (tag, rule), _ -> (
      match v with
      | Value.Variant (t, [ Value.String s ], _) when t = tag -> (
          match rule (Case (tag, [ Str s ], false)) with
          | None -> Some (Time (tag, s))
          | Some why -> error ctx "invalid-time" (I 0 :: path) (Printf.sprintf "not a %s: %s" tag why) (); None)
      | _ -> mismatch ctx path (Printf.sprintf "%s(\"…\")" tag) v; None)
  | (BArray | BMap | BSecret | BStream), _ -> mismatch ctx path "a value (a Stream is a whole file)" v; None

and record ctx (r : rrec) env fs path =
  let table = record_table r in
  let ok = ref true and found = ref 0 in
  let out =
    List.filter_map
      (fun (k, x) ->
        match SMap.find_opt k table.by_key with
        | Some (f, fenv) -> (
            if not f.opt then incr found;
            if f.fdep then hint ctx "deprecated" (K k :: path);
            let fenv = match fenv with Some e -> e | None -> env in
            match decode ctx f.fty fenv x (K k :: path) with
            | Some y -> Some (k, y)
            | None -> ok := false; None)
        | None ->
            if r.rclosed then (error ctx "unknown-field" (K k :: path) ("a field the closed record doesn't list: " ^ Error.quote k) (); ok := false)
            else hint ctx "unlisted-field" (K k :: path);
            None)
      fs
  in
  (* a record's keys are distinct (spec §1): it lacks a field only when
     fewer required ones were found than the type has *)
  if !found < table.required then begin
    let present = List.fold_left (fun s (k, _) -> SSet.add k s) SSet.empty fs in
    SMap.iter
      (fun _ ((f : rfield), _) ->
        if (not f.opt) && not (SSet.mem f.key present) then begin
          ok := false;
          error ctx "missing-field" path ("the record has no field " ^ Error.quote f.key) ()
        end)
      table.by_key
  end;
  if !ok then Some (Rec out) else None

and variant ctx (var : rvar) env tag args path =
  let tbl = variant_table var in
  match SMap.find_opt tag tbl with
  | None ->
      if var.vclosed then (error ctx "unknown-tag" path ("a tag the closed variant doesn't list: " ^ Error.quote tag) (); None)
      (* `< >` lists no tags: any tag is meant, so there is nothing to hint. *)
      else (if not (SMap.is_empty tbl) then hint ctx "unlisted-tag" path; Some (Unknown (tag, args)))
  | Some (c, cenv) -> (
      let cenv = match cenv with Some e -> e | None -> env in
      if c.cdep then hint ctx "deprecated" path;
      let wrong what = error ctx "wrong-payload" path (Printf.sprintf "the tag %s takes %s" (Error.quote tag) what) (); None in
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

(* Runs [f] on a fresh context whose budget is [steps_per_value] times the
   size of [v], the value decoded. *)
let run_ctx ?(cfg = no_config) ?(rules = true) ~first ~hints (v : Value.t) (f : ctx -> 'a) : 'a option * ctx =
  let budget = ref (steps_per_value * (Value.size v + 1)) in
  let ctx = { cfg; first; hints_on = hints; rules; issues = []; errors = 0; hints = 0; steps = ref 0; budget } in
  let r = try Some (f ctx) with Stop -> None | Failed e -> ctx.issues <- Err e :: ctx.issues; None in
  (r, ctx)

let run ?cfg ?rules ~first ~hints (v : Value.t) (f : ctx -> 'a) : 'a option * issue list =
  let r, ctx = run_ctx ?cfg ?rules ~first ~hints v f in
  if ctx.hints > max_hints then
    ctx.issues <- Stopped (Printf.sprintf "%d more hints not shown" (ctx.hints - max_hints)) :: ctx.issues;
  (r, List.rev ctx.issues)

let first_error issues = List.find_map (function Err e -> Some e | _ -> None) issues

(* Decode one value as a definition's type (an item's type, for a stream),
   stopping at the first error. *)
let decode_value ?cfg ?rules ?(path = []) (d : def) (v : Value.t) : (t, error) result =
  match run ?cfg ?rules ~first:true ~hints:false v (fun ctx -> decode ctx (item_type d) empty_env v path) with
  | Some (Some x), _ -> Ok x
  | _, issues -> (
      match first_error issues with
      | Some e -> Error e
      | None -> Error { code = "type-mismatch"; path = "$"; message = "not decoded"; detail = None })

(* ── encoding (spec §15) ── *)

(* Writes a decoded tree back as a value. The tree is the program's: it may
   share parts (a DAG), so the values written are counted as they are made,
   and more than the node limit is `too-many-nodes` at [$] (spec §7, "Size";
   §9.8); deeper than the depth limit is `nesting-too-deep`. A raw value
   ([Any], an unknown value's arguments) counts its recorded size and depth. *)
let encode ?(reveal_secrets = false) ?(limits = Limits.default) ?(path = []) (x : t) : Value.t =
  let nodes = ref 0 in
  let failed code p message = raise (Failed { code; path = path_string p; message; detail = None }) in
  let count n =
    nodes := !nodes + n;
    if !nodes > limits.Limits.max_nodes then
      failed "too-many-nodes" [] (Printf.sprintf "the value would write more than %d values" limits.max_nodes)
  in
  let too_deep () = failed "nesting-too-deep" [] (Printf.sprintf "the value would be nested deeper than %d levels" limits.max_depth) in
  let raw (v : Value.t) = count (Value.size v) in
  (* [depth]: the containers around [y]; past the limit the value is too
     deep whatever [y] is, which bounds the recursion *)
  let rec enc depth path y =
    if depth > limits.max_depth then too_deep ();
    match y with
    | Hosted (_, y) -> enc depth path y
    | Secret s ->
        if reveal_secrets then enc depth path (reveal s)
        else failed "cannot-encode" path "a Secret is written only with revealSecrets"
    | _ -> (
        count 1;
        match y with
        | Int s -> Value.Unsafe.number s
        | Float (f, is32) ->
            if Float.is_nan f then Value.Unsafe.variant "NaN" []
            else if f = Float.infinity then Value.Unsafe.variant "Infinity" []
            else if f = Float.neg_infinity then Value.Unsafe.variant "NegInfinity" []
            else Value.Unsafe.number (if is32 then Floats.write32 f else Floats.write64 f)
        | Dec s -> Value.Unsafe.number s
        | Str s -> Value.Unsafe.string s
        | Byt s -> Value.Unsafe.bytes s
        | Arr l -> Value.Unsafe.array (List.mapi (fun i y -> enc (depth + 1) (I i :: path) y) l)
        | Map l | Rec l -> Value.Unsafe.record (List.map (fun (k, y) -> (k, enc (depth + 1) (K k :: path) y)) l)
        | Case (tag, [], _) -> Value.Unsafe.variant tag []
        | Case (tag, l, true) ->
            (* the record payload is one level with its record (spec §7) *)
            Value.Unsafe.variant tag (List.map (enc depth path) l)
        | Case (tag, l, false) -> Value.Unsafe.variant tag (List.mapi (fun i y -> enc (depth + 1) (I i :: path) y) l)
        | Unknown (tag, args) ->
            let v = Value.Unsafe.variant tag args in
            nodes := !nodes - 1;
            raw v;
            v
        | Any v ->
            nodes := !nodes - 1;
            raw v;
            v
        | Time (tag, s) ->
            count 1;
            Value.Unsafe.variant tag [ Value.Unsafe.string s ]
        | Hosted _ | Secret _ -> assert false)
  in
  let v = enc 0 path x in
  (* the depth as recorded on the value written, raw parts included *)
  if Value.depth v > limits.max_depth then too_deep ();
  v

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
   value. Returns the issues; a syntax or limit error ends the reading. The
   caps of errors and hints are one for the whole check, a stream's items
   together (spec §14). *)
let read_text ?cfg ~first ~hints (d : def) (text : string) (each : int -> t -> unit) : issue list =
  let issues = ref [] in
  let stopped = ref false in
  let errors = ref 0 and hint_count = ref 0 in
  let add l =
    List.iter
      (fun i ->
        match i with
        | Err _ ->
            if not !stopped then begin
              issues := i :: !issues;
              incr errors;
              if first then stopped := true
              else if !errors >= max_errors then begin
                issues := Stopped (Printf.sprintf "the check stopped after %d errors" max_errors) :: !issues;
                stopped := true
              end
            end
        | Syntax _ -> if not !stopped then (issues := i :: !issues; stopped := true)
        | Hint _ -> if !hint_count < max_hints then issues := i :: !issues; incr hint_count
        | Stopped _ -> ())
      l
  in
  let one i v =
    let r, ctx = run_ctx ?cfg ~first ~hints v (fun ctx -> decode ctx (item_type d) empty_env v (if d.is_stream then [ I i ] else [])) in
    let l = List.rev ctx.issues in
    let reported = List.length (List.filter (function Hint _ -> true | _ -> false) l) in
    add l;
    (* the item's hints past its own cap: counted, never reported *)
    hint_count := !hint_count + (ctx.hints - reported);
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
  if !hint_count > max_hints then issues := Stopped (Printf.sprintf "%d more hints not shown" (!hint_count - max_hints)) :: !issues;
  List.rev !issues
