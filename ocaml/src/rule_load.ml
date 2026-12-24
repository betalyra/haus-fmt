(* Loading the rules of a schema file (rules.md §8): the definitions in
   source order, each through its steps (place, scope and kinds, size,
   intervals, patterns, examples), then the functions no definition calls;
   the first error is raised. What loads is compiled ([Rule_eval]) and set on
   the checked types ([Types.def.lang_rule]).

   Sizes are counted without expanding anything, with saturating arithmetic
   (§7). A function's parameters take the kinds of its first call, where its
   body is checked for kinds once; its intervals are checked once per
   combination of its arguments' intervals (§6.4). Functions are inlined
   only when a clause is compiled, after its size passed the limit of 4096
   condition nodes. *)

open Rule_ast
module Auto = Rule_auto
module Cset = Rule_auto.Cset
module E = Rule_eval
module Hashtbl = Ptbl

let fail code (l, c) msg = Error.raise_at code l c msg
let invalid p msg = fail "rule-invalid" p msg
let too_large p msg = fail "rule-too-large" p msg

(* ── saturating counts (§7.1) ── *)

let sat = 1 lsl 50
let ( +! ) a b = min sat (a + b)
let ( *! ) a b = if a = 0 || b = 0 then 0 else if a > sat / b then sat else min sat (a * b)

let max_positions = 1024
let max_tagged_positions = 256
let max_count = 255
let max_pattern_nodes = 65536
let max_captures = 32
let max_digits = 18
let max_cond_nodes = 4096
let max_is_per_clause = 256
let max_fn_params = 32
let max_chars_runs = 4096
let max_nesting = 128
let max_examples = 64

(* ── kinds (§6.1) ── *)

type ctype = CInt | CUInt64 | CDec | CF32 | CF64
type kind = KInt | KCmp of ctype | KText | KBytes | KCond

type capinfo = {
  cname : string;
  is_int : bool;
  maybe : bool;  (** may be absent (§5.4) *)
  range_exprs : (expr * expr) option;
  mutable crange : (int64 * int64) option;  (** evaluated in the step of intervals *)
  cslot : int;  (** its slot in the frame of whoever sees it *)
}

type var =
  | Binder of kind * (int64 * int64) option * int  (** kind, interval of an integer, slot *)
  | Cap of capinfo
  | Param of int

type fninfo = {
  fd : fndef;
  arity : int;
  n_base : int;  (** nodes of the body, parameters counting nothing (§7.4) *)
  uses : int array;  (** how many times each parameter ends up in the inlined body *)
  d_base : int;  (** depth of the body, parameters as names (§7.5) *)
  dpar : int array;  (** the deepest level of each parameter (0 when unused) *)
  mutable kinds : (kind list * kind) option;
      (** its parameters' kinds and its body's, fixed at its first call (§6.4) *)
  ivals : ((int64 * int64) option list, (int64 * int64) option * bool) Hashtbl.t;
      (** the interval of a call, and whether one inside it goes beyond OCaml's integers *)
}

type patinfo = {
  pd : patdef;
  has_conds : bool;
  tagged : bool;  (** has captures or conditions, also through other named patterns *)
  positions : int;
  nodes : int;
  runs : int;  (** §7.8: R *)
  captures : int;  (** its own marker included *)
  condnodes : int;
  depth : int;  (** of its body *)
  longest : int option;
  bound : int option;
  nullable : bool;
  digits_only : bool;
  own_caps : capinfo list;
  pwide : bool;  (** its conditions are evaluated in 64 bits *)
  ucompiled : (E.frame -> bool) list * string option list;
}

type def = DChars of Cset.t | DPat of patinfo | DFn of fninfo

type ctx = {
  defs : (string, def) Hashtbl.t;  (** the character sets, patterns and functions defined so far *)
  called : (string, unit) Hashtbl.t;
  mutable wide : bool;  (** an interval seen since it was reset goes beyond OCaml's integers *)
  budget : int ref;  (** the schema's load cost so far (§7.8), shared by its files *)
}

let find ctx n = Hashtbl.find_opt ctx.defs n

(* ── characters ── *)

let code_points s =
  let rec go i acc = if i >= String.length s then List.rev acc else let c, j = Auto.next_cp s i in go j (c :: acc) in
  go 0 []

let builtin_set = function
  | "digit" -> Some Cset.digit
  | "upper" -> Some Cset.upper
  | "lower" -> Some Cset.lower
  | "alpha" -> Some Cset.alpha
  | "alnum" -> Some Cset.alnum
  | _ -> None

(* "a".."f" (§5.1): one code point each, of one class, not reversed. *)
let range_set p a b =
  match (code_points a, code_points b) with
  | [ x ], [ y ] ->
      let cls c =
        if c >= 48 && c <= 57 then 0 else if c >= 97 && c <= 122 then 1 else if c >= 65 && c <= 90 then 2 else if c >= 128 then 3 else -1
      in
      if cls x < 0 || cls x <> cls y then invalid p "a range's ends are both digits, lowercase or uppercase ASCII letters, or both outside ASCII";
      if x > y then invalid p "a reversed range of characters";
      Cset.range x y
  | _ -> invalid p "a range's ends are one character each"

let is_digit c = c >= '0' && c <= '9'

(* The set a name in a pattern stands for, when it is a character set. *)
let set_of ctx n = match builtin_set n with Some s -> Some s | None -> ( match find ctx n with Some (DChars s) -> Some s | _ -> None)

(* ── patterns: scope (§8.2 step 2) ── *)

let rec nullable ctx (x : pat) =
  match x.p with
  | PStr s -> s = ""
  | PRange _ -> false
  | PRef n -> ( match find ctx n with Some (DPat pi) -> pi.nullable | _ -> false)
  | PSeq l -> List.for_all (nullable ctx) l
  | PAlt l -> List.exists (nullable ctx) l
  | POpt _ | PStar _ -> true
  | PCount (y, n, _) -> n = 0 || nullable ctx y
  | PParen y | PCap (_, y, _) -> nullable ctx y

let rec digits_only ctx (x : pat) =
  match x.p with
  | PStr s -> String.for_all is_digit s
  | PRange (a, b) -> String.length a = 1 && String.length b = 1 && is_digit a.[0] && is_digit b.[0]
  | PRef n -> (
      match find ctx n with
      | Some (DPat pi) -> pi.digits_only
      | _ -> ( match set_of ctx n with Some s -> Cset.subset s Cset.digit | None -> false))
  | PSeq l | PAlt l -> List.for_all (digits_only ctx) l
  | POpt y | PStar y | PCount (y, _, _) | PParen y | PCap (_, y, _) -> digits_only ctx y

let is_lit (e : expr) = match e.e with ENum _ -> true | ENeg { e = ENum _; _ } -> true | _ -> false

let lit_of (e : expr) = match e.e with ENum l -> (false, l) | ENeg { e = ENum l; _ } -> (true, l) | _ -> assert false

(* A literal compared with a float is held exactly by it (§6.6). *)
let check_float_lit p t (l : lit) =
  let max = match t with KCmp CF64 -> Some "9007199254740992" | KCmp CF32 -> Some "16777216" | _ -> None in
  match max with
  | Some m ->
      let d = l.digits in
      if String.length d > String.length m || (String.length d = String.length m && d > m) then
        invalid p ("a literal compared with a float is at most " ^ m ^ " in magnitude")
  | None -> ()

let cmp_name = function Eq -> "==" | Ne -> "!=" | Le -> "<=" | Ge -> ">=" | Lt -> "<" | Gt -> ">"

(* The kind of an expression (§6), with [vars] for its names, in the order the
   text is written; the arguments of a call are checked where they are
   written, before the call. A function's first call fixes its parameters'
   kinds, and its body is checked there; a later call passes the same kinds,
   else it is [rule-invalid] (§6.4). *)
let rec kind_of ctx (vars : string -> var option) (params : kind array) (e : expr) : kind =
  let k = kind_of ctx vars params in
  let need want x = if k x <> want then invalid x.epos "an operand of another kind" in
  match e.e with
  | ENum _ -> KInt
  | EStr _ -> KText
  | EName n -> (
      match vars n with
      | None -> invalid e.epos (Error.quote n ^ " is not defined here")
      | Some (Binder (kd, _, _)) -> kd
      | Some (Cap c) ->
          if c.maybe then invalid e.epos ("the capture " ^ n ^ " may be absent: use has(" ^ n ^ ") or " ^ n ^ " ?? a default");
          if c.is_int then KInt else KText
      | Some (Param j) -> params.(j))
  | EParen x -> k x
  | ENeg x -> need KInt x; KInt
  | ENot x -> need KCond x; KCond
  | EIf (c, a, b) ->
      need KCond c;
      let ka = k a in
      let kb = k b in
      if ka <> kb || not (ka = KInt || ka = KCond) then invalid e.epos "if takes two integers or two conditions";
      ka
  | EOr l | EAnd l -> List.iter (need KCond) l; KCond
  | ECmp (op, a, b) ->
      let ka = k a in
      let kb = k b in
      (match (ka, kb) with
      | KInt, KInt -> ()
      | KText, KText when op = Eq || op = Ne -> ()
      | KCmp x, KCmp y when x = y -> ()
      | KCmp _, KInt when is_lit b -> check_float_lit b.epos ka (snd (lit_of b))
      | KInt, KCmp _ when is_lit a -> check_float_lit a.epos kb (snd (lit_of a))
      | _ -> invalid e.epos ("operands of " ^ cmp_name op ^ " of kinds it doesn't compare"));
      KCond
  | ERange (a, lo, hi) ->
      (match k a with
      | KInt -> need KInt lo; need KInt hi
      | KCmp _ as t ->
          List.iter
            (fun x ->
              if not (is_lit x) then invalid x.epos "the ends of a range on a compared-only number are literals";
              ignore (k x);
              check_float_lit x.epos t (snd (lit_of x)))
            [ lo; hi ]
      | _ -> invalid e.epos "in .. takes an integer or a compared-only number");
      KCond
  | ESet (a, items) ->
      (match k a with
      | KInt -> List.iter (function LNum _ -> () | LStr _ -> invalid e.epos "a set of numbers holds numbers") items
      | KText -> List.iter (function LStr _ -> () | LNum _ -> invalid e.epos "a set of texts holds strings") items
      | KCmp _ as t ->
          List.iter (function LNum (_, l) -> check_float_lit e.epos t l | LStr _ -> invalid e.epos "a set of numbers holds numbers") items
      | _ -> invalid e.epos "in { … } takes an integer, a text or a compared-only number");
      KCond
  | EChain (first, ops) ->
      need KInt first;
      ignore
        (List.fold_left
           (fun acc_lit (op, x) ->
             (match op with
             | Add | Sub -> need KInt x
             | Mul ->
                 need KInt x;
                 if not (acc_lit || is_lit x) then invalid x.epos "* takes a number literal on one side"
             | Div | Mod -> (
                 match x.e with
                 | ENum l when l.digits <> "0" -> ()
                 | _ -> invalid x.epos "div and mod take a positive number literal"));
             false)
           (is_lit first) ops);
      KInt
  | ELen args -> (
      match args with
      | [ x ] -> ( match k x with KText | KBytes -> KInt | _ -> invalid x.epos "len takes a text or bytes")
      | _ -> invalid e.epos "len takes one argument")
  | EHas args -> (
      match args with
      | [ { e = EName n; _ } ] -> ( match vars n with Some (Cap _) -> KCond | _ -> invalid e.epos "has takes a capture")
      | _ -> invalid e.epos "has takes one capture")
  | EDefault (n, d) -> (
      match (vars n, d) with
      | Some (Cap c), LNum _ when c.is_int -> KInt
      | Some (Cap c), LStr _ when not c.is_int -> KText
      | Some (Cap _), _ -> invalid e.epos "the default of ?? is a literal of the capture's kind"
      | _ -> invalid e.epos "?? takes a capture")
  | ECall (f, args) -> (
      match find ctx f with
      | Some (DFn fi) ->
          if List.length args <> fi.arity then invalid e.epos (Printf.sprintf "%s takes %d arguments" f fi.arity);
          let kinds = List.rev (List.fold_left (fun acc x -> k x :: acc) [] args) in
          (match fi.kinds with
          | Some (fixed, r) ->
              if kinds <> fixed then
                invalid e.epos (f ^ " is called with other kinds than at its first call: a function's parameters take one kind");
              r
          | None ->
              let r = kind_of ctx (fun n -> param_var fi n) (Array.of_list kinds) fi.fd.body in
              fi.kinds <- Some (kinds, r);
              r)
      | _ -> invalid e.epos (Error.quote f ^ " is no function defined before"))

and param_var fi n =
  let rec go i = function [] -> None | (p, _) :: r -> if p = n then Some (Param i) else go (i + 1) r in
  go 0 fi.fd.params

(* Every call in an expression: the functions it names are called. *)
let rec calls (e : expr) (f : string -> unit) =
  let c x = calls x f in
  match e.e with
  | ENum _ | EStr _ | EName _ | EDefault _ -> ()
  | EParen x | ENeg x | ENot x -> c x
  | EIf (a, b, d) | ERange (a, b, d) -> c a; c b; c d
  | EOr l | EAnd l | ELen l | EHas l -> List.iter c l
  | ECmp (_, a, b) -> c a; c b
  | ESet (a, _) -> c a
  | EChain (x, ops) -> c x; List.iter (fun (_, y) -> c y) ops
  | ECall (g, l) -> f g; List.iter c l

let rec pat_calls (x : pat) f =
  match x.p with
  | PStr _ | PRange _ | PRef _ -> ()
  | PSeq l | PAlt l -> List.iter (fun y -> pat_calls y f) l
  | POpt y | PStar y | PCount (y, _, _) | PParen y -> pat_calls y f
  | PCap (_, y, r) -> pat_calls y f; Option.iter (fun (a, b) -> calls a f; calls b f) r

(* Step 2 for a pattern: names, ranges, counts, captures. Returns its own
   captures, in order, with slots from [first_slot]. *)
let scope_pat ctx ~(forbidden : string -> bool) ~first_slot (x : pat) : capinfo list =
  let caps = ref [] in
  let no_vars _ = None in
  let rec go ~rep ~maybe (x : pat) =
    match x.p with
    | PStr _ -> ()
    | PRange (a, b) -> ignore (range_set x.ppos a b)
    | PRef n -> (
        match (builtin_set n, find ctx n) with
        | Some _, _ | None, Some (DChars _) -> ()
        | None, Some (DPat pi) -> if rep && pi.tagged then invalid x.ppos ("the pattern " ^ n ^ " has captures or conditions, inside a repetition")
        | _ -> invalid x.ppos (Error.quote n ^ " is no character set or pattern defined before"))
    | PSeq l -> List.iter (go ~rep ~maybe) l
    | PAlt l -> List.iter (go ~rep ~maybe:true) l
    | POpt y -> go ~rep ~maybe:true y
    | PStar y -> go ~rep:true ~maybe y
    | PCount (y, n, m) ->
        (match m with Some m when m < n -> invalid x.ppos "a reversed count" | _ -> ());
        go ~rep:true ~maybe y
    | PParen y -> go ~rep ~maybe y
    | PCap (n, y, range) ->
        if rep then invalid x.ppos "a capture inside a repetition";
        if forbidden n || List.exists (fun c -> c.cname = n) !caps then invalid x.ppos ("the name " ^ n ^ " is bound twice");
        go ~rep ~maybe y;
        (match range with
        | Some (a, b) ->
            if not (digits_only ctx y) then invalid x.ppos "an integer capture reads digits only";
            if nullable ctx y then invalid x.ppos "an integer capture doesn't accept the empty text";
            List.iter (fun e -> if kind_of ctx no_vars [||] e <> KInt then invalid e.epos "a capture's range is of integers") [ a; b ]
        | None -> ());
        caps := { cname = n; is_int = range <> None; maybe; range_exprs = range; crange = None; cslot = first_slot + List.length !caps } :: !caps
  in
  go ~rep:false ~maybe:false x;
  List.rev !caps

(* ── sizes (§7) ── *)

(* Nodes (§7.4) of an expression in a body with [params]: its own, and how
   many times each parameter ends up in it. *)
let rec enodes ctx params (e : expr) : int * int array =
  let np = List.length params in
  let zero () = Array.make np 0 in
  let leaf = (1, zero ()) in
  let plus a b = Array.map2 ( +! ) a b in
  let sum parts extra =
    List.fold_left (fun (n, u) x -> let n', u' = enodes ctx params x in (n +! n', plus u u')) (extra, zero ()) parts
  in
  match e.e with
  | ENum _ | EStr _ | EHas _ | EDefault _ -> leaf
  | ENeg { e = ENum _; _ } -> leaf
  | EName n -> (
      let rec idx i = function [] -> None | p :: r -> if p = n then Some i else idx (i + 1) r in
      match idx 0 params with
      | Some j -> let u = zero () in u.(j) <- 1; (0, u)
      | None -> leaf)
  | EParen x -> enodes ctx params x
  | ENeg x | ENot x -> sum [ x ] 1
  | ELen l -> sum l 1
  | ECmp (_, a, b) -> sum [ a; b ] 1
  | EIf (a, b, c) | ERange (a, b, c) -> sum [ a; b; c ] 1
  | EOr l | EAnd l -> sum l (List.length l - 1)
  | ESet (a, items) -> sum [ a ] (1 + List.length items)
  | EChain (x, ops) -> sum (x :: List.map snd ops) (List.length ops)
  | ECall (f, args) -> (
      match find ctx f with
      | Some (DFn fi) ->
          List.fold_left
            (fun (n, u) (i, a) ->
              let m = if i < fi.arity && fi.uses.(i) > 0 then fi.uses.(i) else 1 in
              let n', u' = enodes ctx params a in
              (n +! (m *! n'), plus u (Array.map (fun x -> m *! x) u')))
            (fi.n_base, zero ())
            (List.mapi (fun i a -> (i, a)) args)
      | _ -> sum args 0)

(* Depth (§7.5) of an expression in a body with [params]: its own, and the
   deepest level of each parameter (-1 when absent). *)
let rec edepth ctx params (e : expr) : int * int array =
  let np = List.length params in
  let none () = Array.make np (-1) in
  let up (d, ps) = (d + 1, Array.map (fun p -> if p < 0 then p else p + 1) ps) in
  let deepest parts =
    List.fold_left
      (fun (d, ps) x -> let d', ps' = edepth ctx params x in (max d d', Array.map2 max ps ps'))
      (0, none ()) parts
  in
  match e.e with
  | ENum _ | EStr _ | EHas _ | EDefault _ -> (0, none ())
  | ENeg { e = ENum _; _ } -> (0, none ())
  | EName n -> (
      let rec idx i = function [] -> None | p :: r -> if p = n then Some i else idx (i + 1) r in
      match idx 0 params with
      | Some j -> let ps = none () in ps.(j) <- 0; (0, ps)
      | None -> (0, none ()))
  | EParen x | ENeg x | ENot x -> up (edepth ctx params x)
  | ELen l -> up (deepest l)
  | EIf (a, b, c) -> up (deepest [ a; b; c ])
  | ERange (a, b, c) -> deepest [ a; b; c ]
  | EOr l | EAnd l -> deepest l
  | ECmp (_, a, b) -> deepest [ a; b ]
  | ESet (a, _) -> deepest [ a ]
  | EChain (x, ops) -> deepest (x :: List.map snd ops)
  | ECall (f, args) -> (
      match find ctx f with
      | Some (DFn fi) ->
          let d = ref fi.d_base and ps = ref (none ()) in
          List.iteri
            (fun i a ->
              let di = if i < fi.arity then fi.dpar.(i) else 0 in
              let da, pa = edepth ctx params a in
              d := max !d (di + da);
              ps := Array.map2 (fun p q -> if q < 0 then p else max p (di + q)) !ps pa)
            args;
          up (!d, !ps)
      | _ -> up (deepest args))

let nodes ctx e = fst (enodes ctx [] e)
let depth ctx e = fst (edepth ctx [] e)


type pm = {
  mpos : int;
  mnodes : int;
  mruns : int;  (** the runs of its positions' sets, summed (§7.8: R) *)
  mcaps : int;
  mcnodes : int;  (** condition nodes: named patterns' conditions and capture range ends *)
  mdepth : int;
  mlongest : int option;
  mtagged : bool;
}

let opt_map2 f a b = match (a, b) with Some x, Some y -> Some (f x y) | _ -> None

(* The counts of a pattern, without expanding anything (§7.2, §7.3, §7.8). *)
let rec metrics ctx (x : pat) : pm =
  let leaf n = { mpos = n; mnodes = 1 +! n; mruns = n; mcaps = 0; mcnodes = 0; mdepth = 0; mlongest = Some n; mtagged = false } in
  let combine ~longest parts =
    let ms = List.map (metrics ctx) parts in
    List.fold_left
      (fun a m ->
        {
          mpos = a.mpos +! m.mpos;
          mnodes = a.mnodes +! m.mnodes;
          mruns = a.mruns +! m.mruns;
          mcaps = a.mcaps +! m.mcaps;
          mcnodes = a.mcnodes +! m.mcnodes;
          mdepth = max a.mdepth m.mdepth;
          mlongest = longest a.mlongest m.mlongest;
          mtagged = a.mtagged || m.mtagged;
        })
      { (leaf 0) with mnodes = 1; mlongest = Some 0 }
      ms
  in
  match x.p with
  | PStr s -> { (leaf (E.length s)) with mnodes = 1 +! E.length s }
  | PRange _ -> { (leaf 1) with mnodes = 1 }
  | PRef n -> (
      match find ctx n with
      | Some (DPat pi) ->
          {
            mpos = pi.positions;
            mnodes = pi.nodes;
            mruns = pi.runs;
            mcaps = pi.captures;
            mcnodes = pi.condnodes;
            mdepth = 1 + pi.depth;
            mlongest = pi.longest;
            mtagged = pi.tagged;
          }
      | _ -> { (leaf 1) with mnodes = 1; mruns = (match set_of ctx n with Some s -> Cset.runs s | None -> 1) })
  | PSeq l -> combine ~longest:(opt_map2 ( +! )) l
  | PAlt l -> combine ~longest:(opt_map2 max) l
  | POpt y -> let m = metrics ctx y in { m with mnodes = 1 +! m.mnodes }
  | PStar y -> let m = metrics ctx y in { m with mnodes = 1 +! m.mnodes; mlongest = (if m.mlongest = Some 0 then Some 0 else None) }
  | PParen y -> let m = metrics ctx y in { m with mdepth = m.mdepth + 1 }
  | PCap (_, y, range) ->
      let m = metrics ctx y in
      let rn, rd = match range with Some (a, b) -> (nodes ctx a +! nodes ctx b, max (depth ctx a) (depth ctx b)) | None -> (0, 0) in
      { m with mnodes = 1 +! m.mnodes; mcaps = 1 +! m.mcaps; mcnodes = m.mcnodes +! rn; mdepth = 1 + max m.mdepth rd; mtagged = true }
  | PCount (y, n, Some k) ->
      let m = metrics ctx y in
      {
        m with
        mpos = k *! m.mpos;
        mnodes = 1 +! (k *! m.mnodes) +! max 0 (k - n);
        mruns = k *! m.mruns;
        mcaps = k *! m.mcaps;
        mcnodes = k *! m.mcnodes;
        mlongest = (if k = 0 then Some 0 else Option.map (fun l -> k *! l) m.mlongest);
      }
  | PCount (y, n, None) ->
      let m = metrics ctx y in
      {
        m with
        mpos = (n +! 1) *! m.mpos;
        mnodes = 1 +! (n *! m.mnodes) +! 1 +! m.mnodes;
        mruns = (n +! 1) *! m.mruns;
        mcaps = (n +! 1) *! m.mcaps;
        mcnodes = (n +! 1) *! m.mcnodes;
        mlongest = (if m.mlongest = Some 0 then Some 0 else None);
      }

(* The load cost of a schema (§7.8): one sum for every file a schema loads,
   each use's cost N + P × (P + R) added in the size step, before its
   automaton is built; the use that brings the sum above 2^24 is
   `rule-too-large`. *)
let max_load_cost = 1 lsl 24

let charge ctx p (m : pm) =
  let cost = m.mnodes +! (m.mpos *! (m.mpos +! m.mruns)) in
  ctx.budget := !(ctx.budget) +! cost;
  if !(ctx.budget) > max_load_cost then
    too_large p (Printf.sprintf "the schema's patterns cost more than %d to load (rules.md §7.8)" max_load_cost)

(* A text, `by` or `otherwise` (§4.1): no control or bidirectional character,
   U+2028 or U+2029 after its escapes (the step of scope and kinds), at most
   512 characters (the size step). *)
let text_chars p (s : string) =
  let i = ref 0 in
  while !i < String.length s do
    let c, j = Auto.next_cp s !i in
    if c < 0x20 || (c >= 0x7F && c <= 0x9F) || (c >= 0x202A && c <= 0x202E) || (c >= 0x2066 && c <= 0x2069) || c = 0x2028 || c = 0x2029
    then invalid p (Printf.sprintf "a text holds U+%04X: a control or bidirectional character, U+2028 or U+2029" c);
    i := j
  done

let max_text = 512
let text_length p (s : string) = if E.length s > max_text then too_large p "a text longer than 512 characters"
let opt_text f p = function Some s -> f p s | None -> ()

(* The counts and integer captures written in a pattern (§5.1, §5.4). *)
let rec check_counts ctx (x : pat) =
  match x.p with
  | PStr _ | PRange _ | PRef _ -> ()
  | PSeq l | PAlt l -> List.iter (check_counts ctx) l
  | POpt y | PStar y | PParen y -> check_counts ctx y
  | PCount (y, n, m) ->
      if n > max_count || (match m with Some m -> m > max_count | None -> false) then too_large x.ppos "a count above 255";
      check_counts ctx y
  | PCap (_, y, range) ->
      (if range <> None then
         match (metrics ctx y).mlongest with
         | Some l when l <= max_digits -> ()
         | _ -> too_large x.ppos "an integer capture of more than 18 digits");
      check_counts ctx y

let check_pattern_size ctx ~marker (x : pat) (m : pm) ~depth =
  check_counts ctx x;
  let tagged = m.mtagged || marker in
  if m.mpos > (if tagged then max_tagged_positions else max_positions) then too_large x.ppos "too many positions";
  if m.mnodes > max_pattern_nodes then too_large x.ppos "too many nodes";
  if m.mcaps +! (if marker then 1 else 0) > max_captures then too_large x.ppos "too many captures";
  if depth > max_nesting then too_large x.ppos "nested deeper than 128 levels"

(* The bound of length first (§9.2). [len_bound c] is the smallest `len(c) <= n`
   on the capture [c] spanning the whole pattern, if any. *)
let rec bound ctx (x : pat) : int option =
  match x.p with
  | PStr s -> Some (E.length s)
  | PRange _ -> Some 1
  | PRef n -> ( match find ctx n with Some (DPat pi) -> pi.bound | _ -> Some 1)
  | PSeq l -> List.fold_left (fun a y -> opt_map2 ( +! ) a (bound ctx y)) (Some 0) l
  | PAlt l -> List.fold_left (fun a y -> opt_map2 max a (bound ctx y)) (Some 0) l
  | POpt y | PParen y | PCap (_, y, _) -> bound ctx y
  | PStar y | PCount (y, _, None) -> if (metrics ctx y).mlongest = Some 0 then Some 0 else None
  | PCount (y, _, Some m) -> if m = 0 then Some 0 else Option.map (fun b -> m *! b) (bound ctx y)

let len_bound (x : pat) (conds : cond list) =
  match x.p with
  | PCap (c, _, _) ->
      List.fold_left
        (fun acc (cd : cond) ->
          match cd.c with
          | CExpr { e = ECmp (Le, { e = ELen [ { e = EName c'; _ } ]; _ }, { e = ENum { value = Some n; _ }; _ }); _ }
            when c' = c && Int64.compare n (Int64.of_int sat) < 0 ->
              let n = Int64.to_int n in
              Some (match acc with Some a -> min a n | None -> n)
          | _ -> acc)
        None conds
  | _ -> None

let min_opt a b = match (a, b) with Some x, Some y -> Some (min x y) | Some x, None | None, Some x -> Some x | None, None -> None

(* ── intervals (§6.5) ── *)

exception Overflow

let ge0 a = Int64.compare a 0L >= 0

let add a b =
  let s = Int64.add a b in
  if ge0 a = ge0 b && ge0 s <> ge0 a then raise Overflow else s

let sub a b =
  let s = Int64.sub a b in
  if ge0 a <> ge0 b && ge0 s <> ge0 a then raise Overflow else s

let neg a = if a = Int64.min_int then raise Overflow else Int64.neg a

let mul a k =
  if a = 0L || k = 0L then 0L
  else
    let p = Int64.mul a k in
    if (a = -1L && k = Int64.min_int) || (k = -1L && a = Int64.min_int) || Int64.div p k <> a then raise Overflow else p

let hull (a, b) (c, d) = (min a c, max b d)

let lit_value p (l : lit) = match l.value with Some v -> v | None -> invalid p "a literal beyond 64 bits"

(* The interval of an integer expression ([None] for other kinds); every one
   inside it must fit 64 bits, else `rule-invalid`. *)
let fits_int v = Int64.compare v (Int64.of_int min_int) >= 0 && Int64.compare v (Int64.of_int max_int) <= 0

let rec ival ctx vars params e =
  let r = ival' ctx vars params e in
  (match r with Some (lo, hi) when not (fits_int lo && fits_int hi) -> ctx.wide <- true | _ -> ());
  r

and ival' ctx (vars : string -> var option) (params : (int64 * int64) option array) (e : expr) : (int64 * int64) option =
  let iv = ival ctx vars params in
  let get x = match iv x with Some r -> r | None -> (0L, 0L) in
  let guard f = try f () with Overflow -> invalid e.epos "an integer expression that may not fit 64 bits" in
  match e.e with
  | ENum l -> let v = lit_value e.epos l in Some (v, v)
  | EStr _ -> None
  | EName n -> (
      match vars n with
      | Some (Binder (KInt, r, _)) -> r
      | Some (Cap c) when c.is_int -> c.crange
      | Some (Param j) -> params.(j)
      | _ -> None)
  | EParen x -> iv x
  | ENeg x ->
      let lo, hi = get x in
      guard (fun () -> Some (neg hi, neg lo))
  | ENot x -> ignore (iv x); None
  | EIf (c, a, b) -> (
      ignore (iv c);
      match (iv a, iv b) with Some x, Some y -> Some (hull x y) | _ -> None)
  | EOr l | EAnd l -> List.iter (fun x -> ignore (iv x)) l; None
  | ECmp (_, a, b) -> ignore (iv a); ignore (iv b); None
  | ERange (a, b, c) -> ignore (iv a); ignore (iv b); ignore (iv c); None
  | ESet (a, _) -> ignore (iv a); None
  | EChain (first, ops) ->
      let r =
        List.fold_left
          (fun (lo, hi) (op, x) ->
            guard (fun () ->
                match op with
                | Add -> let lo2, hi2 = get x in (add lo lo2, add hi hi2)
                | Sub -> let lo2, hi2 = get x in (sub lo hi2, sub hi lo2)
                | Mul ->
                    let lo2, hi2 = get x in
                    let a, b, k = if lo2 = hi2 && is_lit x then (lo, hi, lo2) else (lo2, hi2, lo) in
                    let p = mul a k and q = mul b k in
                    (min p q, max p q)
                | Div ->
                    let k = Option.get (iv x) |> fst in
                    (E.fdiv lo k, E.fdiv hi k)
                | Mod ->
                    let k = Option.get (iv x) |> fst in
                    (0L, Int64.pred k)))
          (get first) ops
      in
      Some r
  | ELen l -> List.iter (fun x -> ignore (iv x)) l; Some (0L, 16777216L)
  | EHas _ -> None
  | EDefault (n, d) -> (
      match (vars n, d) with
      | Some (Cap c), LNum (negated, l) ->
          let v = lit_value e.epos l in
          let v = if negated then Int64.neg v else v in
          Option.map (fun r -> hull r (v, v)) c.crange
      | _ -> None)
  | ECall (f, args) -> (
      let args = List.map iv args in
      match find ctx f with
      | Some (DFn fi) -> (
          match Hashtbl.find_opt fi.ivals args with
          | Some (r, w) -> if w then ctx.wide <- true; r
          | None ->
              let outer = ctx.wide in
              ctx.wide <- false;
              let r = ival ctx (param_var fi) (Array.of_list args) fi.fd.body in
              let w = ctx.wide in
              Hashtbl.replace fi.ivals args (r, w);
              ctx.wide <- outer || w;
              r)
      | _ -> None)

(* ── compiling expressions (§9.4) ── *)

(* The integers of a compiled condition: OCaml's own where every interval of
   the clause fits them, else 64-bit. *)
module type NUM = sig
  type t

  val of_int64 : int64 -> t option
  val of_int : int -> t
  val get : E.value -> t
  val zero : t
  val neg : t -> t
  val add : t -> t -> t
  val sub : t -> t -> t
  val mul : t -> t -> t
  val fdiv : t -> t -> t
  val fmod : t -> t -> t
  val compare : t -> t -> int
  val equal : t -> t -> bool
end

module Native : NUM with type t = int = struct
  type t = int

  let of_int64 v = if fits_int v then Some (Int64.to_int v) else None
  let of_int x = x
  let get = function E.I x -> x | _ -> 0
  let zero = 0
  let neg x = -x
  let add = ( + )
  let sub = ( - )
  let mul = ( * )
  let fdiv a k = let q = a / k in if a mod k <> 0 && a < 0 then q - 1 else q
  let fmod a k = let r = a mod k in if r < 0 then r + k else r
  let compare (a : int) b = if a < b then -1 else if a > b then 1 else 0
  let equal (a : int) b = a = b
end

module Wide : NUM with type t = int64 = struct
  type t = int64

  let of_int64 v = Some v
  let of_int = Int64.of_int
  let get = function E.L x -> x | E.I x -> Int64.of_int x | _ -> 0L
  let zero = 0L
  let neg = Int64.neg
  let add = Int64.add
  let sub = Int64.sub
  let mul = Int64.mul
  let fdiv = E.fdiv
  let fmod = E.fmod
  let compare = Int64.compare
  let equal = Int64.equal
end

let lit_num t (negated, (l : lit)) =
  let s = (if negated then "-" else "") ^ l.digits in
  match t with
  | CInt | CUInt64 -> E.Big s
  | CDec -> E.Dec s
  | CF32 | CF64 -> E.Flt (float_of_string s)

(* [a op b] as [b (flip op) a]. *)
let flip = function Le -> Ge | Ge -> Le | Lt -> Gt | Gt -> Lt | (Eq | Ne) as op -> op

let cmp_int op : int -> bool =
  match op with Eq -> ( = ) 0 | Ne -> ( <> ) 0 | Le -> ( >= ) 0 | Ge -> ( <= ) 0 | Lt -> ( > ) 0 | Gt -> ( < ) 0

module Compile (N : NUM) = struct
  type cexp =
    | CI of (E.frame -> N.t)
    | CT of (E.frame -> E.value)
    | CB of (E.frame -> string)
    | CN of ctype * (E.frame -> E.num)
    | CC of (E.frame -> bool)

  type cvar = Slot of kind * int | Arg of cexp

  let rec any f = function [] -> false | g :: r -> g f || any f r
  let rec all f = function [] -> true | g :: r -> g f && all f r
  let rec mem_int v = function [] -> false | w :: r -> N.equal v w || mem_int v r
  let rec mem_text v = function [] -> false | w :: r -> E.text_is v w || mem_text v r

  let int_lit (l : lit) negated =
    match Option.bind l.value N.of_int64 with Some v -> Some (if negated then N.neg v else v) | None -> None

  (* Inlines calls: bounded, as the clause's nodes (calls inlined) are at most 4096. *)
  let rec compile ctx (vars : string -> cvar option) (e : expr) : cexp =
    let c = compile ctx vars in
    let ci x = match c x with CI f -> f | _ -> fun _ -> N.zero in
    let cc x = match c x with CC f -> f | _ -> fun _ -> false in
    match e.e with
    | ENum l -> let v = Option.value (int_lit l false) ~default:N.zero in CI (fun _ -> v)
    | EStr s -> let v = E.T s in CT (fun _ -> v)
    | EName n -> (
        match vars n with
        | Some (Arg a) -> a
        | Some (Slot (KInt, i)) -> CI (fun f -> N.get (E.get f i))
        | Some (Slot (KText, i)) -> CT (fun f -> E.get f i)
        | Some (Slot (KBytes, i)) -> CB (fun f -> match E.get f i with E.B s -> s | _ -> "")
        | Some (Slot (KCmp t, i)) -> CN (t, fun f -> match E.get f i with E.N x -> x | _ -> E.Big "0")
        | _ -> CC (fun _ -> false))
    | EParen x -> c x
    | ENeg x -> let g = ci x in CI (fun f -> N.neg (g f))
    | ENot x -> let g = cc x in CC (fun f -> not (g f))
    | EIf (k, a, b) -> (
        let g = cc k in
        match (c a, c b) with
        | CI x, CI y -> CI (fun f -> if g f then x f else y f)
        | CC x, CC y -> CC (fun f -> if g f then x f else y f)
        | _ -> CC (fun _ -> false))
    | EOr l -> let gs = List.map cc l in CC (fun f -> any f gs)
    | EAnd l -> let gs = List.map cc l in CC (fun f -> all f gs)
    | ECmp (op, { e = ELen [ t ]; _ }, { e = ENum l; _ }) when is_text (c t) -> len_against (c t) (text_slot vars t) op l
    | ECmp (op, { e = ENum l; _ }, { e = ELen [ t ]; _ }) when is_text (c t) -> len_against (c t) (text_slot vars t) (flip op) l
    | ECmp (op, a, b) -> (
        let test = cmp_int op in
        match (c a, c b) with
        | CI x, CI y -> (
            match op with
            | Eq -> CC (fun f -> N.equal (x f) (y f))
            | Ne -> CC (fun f -> not (N.equal (x f) (y f)))
            | Le -> CC (fun f -> N.compare (x f) (y f) <= 0)
            | Ge -> CC (fun f -> N.compare (x f) (y f) >= 0)
            | Lt -> CC (fun f -> N.compare (x f) (y f) < 0)
            | Gt -> CC (fun f -> N.compare (x f) (y f) > 0))
        | CT x, CT y -> (
            match (a.e, b.e) with
            | _, EStr l -> text_against x (text_slot vars a) (op = Eq) l
            | EStr l, _ -> text_against y (text_slot vars b) (op = Eq) l
            | _ -> if op = Eq then CC (fun f -> E.text_equal (x f) (y f)) else CC (fun f -> not (E.text_equal (x f) (y f))))
        | CN (_, x), CN (_, y) -> CC (fun f -> test (E.compare_num (x f) (y f)))
        | CN (t, x), CI _ -> let l = lit_num t (lit_of b) in CC (fun f -> test (E.compare_num (x f) l))
        | CI _, CN (t, y) -> let l = lit_num t (lit_of a) in CC (fun f -> test (E.compare_num l (y f)))
        | _ -> CC (fun _ -> false))
    | ERange (a, lo, hi) -> (
        match c a with
        | CI x ->
            let l = ci lo and h = ci hi in
            CC (fun f -> let v = x f in N.compare (l f) v <= 0 && N.compare v (h f) <= 0)
        | CN (t, x) ->
            let l = lit_num t (lit_of lo) and h = lit_num t (lit_of hi) in
            CC (fun f -> let v = x f in E.compare_num l v <= 0 && E.compare_num v h <= 0)
        | _ -> CC (fun _ -> false))
    | ESet (a, items) -> (
        match c a with
        | CI x ->
            (* a literal beyond what a value can be matches nothing (§6.5) *)
            let vs = List.filter_map (function LNum (n, l) -> int_lit l n | LStr _ -> None) items in
            CC (fun f -> mem_int (x f) vs)
        | CT x ->
            let vs = List.filter_map (function LStr s -> Some s | LNum _ -> None) items in
            CC (fun f -> mem_text (x f) vs)
        | CN (t, x) ->
            let vs = List.filter_map (function LNum (n, l) -> Some (lit_num t (n, l)) | LStr _ -> None) items in
            CC (fun f -> let v = x f in List.exists (fun w -> E.compare_num v w = 0) vs)
        | _ -> CC (fun _ -> false))
    | EChain (first, ops) ->
        let lit x = match x.e with ENum l -> Option.value (int_lit l false) ~default:N.zero | _ -> N.zero in
        CI
          (List.fold_left
             (fun acc (op, x) ->
               match op with
               | Add -> let g = ci x in fun f -> N.add (acc f) (g f)
               | Sub -> let g = ci x in fun f -> N.sub (acc f) (g f)
               | Mul -> let g = ci x in fun f -> N.mul (acc f) (g f)
               | Div -> let k = lit x in fun f -> N.fdiv (acc f) k
               | Mod -> let k = lit x in fun f -> N.fmod (acc f) k)
             (ci first) ops)
    | ELen [ x ] -> (
        match c x with
        | CT g -> CI (fun f -> N.of_int (E.text_length (g f)))
        | CB g -> CI (fun f -> N.of_int (String.length (g f)))
        | _ -> CI (fun _ -> N.zero))
    | ELen _ -> CI (fun _ -> N.zero)
    | EHas [ { e = EName n; _ } ] -> (
        match vars n with Some (Slot (_, i)) -> CC (fun f -> match E.get f i with E.Absent -> false | _ -> true) | _ -> CC (fun _ -> false))
    | EHas _ -> CC (fun _ -> false)
    | EDefault (n, d) -> (
        match (vars n, d) with
        | Some (Slot (_, i)), LNum (negated, l) ->
            let v = Option.value (int_lit l negated) ~default:N.zero in
            CI (fun f -> match E.get f i with E.Absent -> v | x -> N.get x)
        | Some (Slot (_, i)), LStr s ->
            let d = E.T s in
            CT (fun f -> match E.get f i with E.Absent -> d | x -> x)
        | _ -> CC (fun _ -> false))
    | ECall (g, args) -> (
        match find ctx g with
        | Some (DFn fi) ->
            let args = Array.of_list (List.map c args) in
            compile ctx (fun n -> match param_var fi n with Some (Param j) -> Some (Arg args.(j)) | _ -> None) fi.fd.body
        | _ -> CC (fun _ -> false))

  and is_text = function CT _ -> true | _ -> false

  (* The frame slot of a text that is a name, read without a closure of its own. *)
  and text_slot vars (e : expr) = match e.e with EName n -> ( match vars n with Some (Slot (KText, i)) -> Some i | _ -> None) | _ -> None

  (* A text equal, or not, to a literal [l]. *)
  and text_against x slot eq (l : string) =
    match slot with
    | Some i -> if eq then CC (fun f -> E.text_is (E.get f i) l) else CC (fun f -> not (E.text_is (E.get f i) l))
    | None -> if eq then CC (fun f -> E.text_is (x f) l) else CC (fun f -> not (E.text_is (x f) l))

  (* The length of a text against a literal [l] (§6.2): a text of at most k
     bytes has at most k code points, and no more than k + 1 are counted. *)
  and len_against t slot op (l : lit) =
    let g = match (slot, t) with Some i, _ -> fun f -> E.get f i | None, CT g -> g | None, _ -> fun _ -> E.Absent in
    let k = match l.value with Some v when Int64.compare v (Int64.of_int max_int) < 0 -> Int64.to_int v | _ -> max_int - 1 in
    match op with
    | Le -> CC (fun f -> E.at_most (g f) k)
    | Lt -> CC (fun f -> E.at_most (g f) (k - 1))
    | Gt -> CC (fun f -> not (E.at_most (g f) k))
    | Ge -> CC (fun f -> not (E.at_most (g f) (k - 1)))
    | Eq -> CC (fun f -> let v = g f in E.at_most v k && not (E.at_most v (k - 1)))
    | Ne -> CC (fun f -> let v = g f in E.at_most v (k - 1) || not (E.at_most v k))

  let cond ctx slots e =
    match compile ctx (fun n -> Option.map (fun (k, i) -> Slot (k, i)) (slots n)) e with CC f -> f | _ -> fun _ -> false
end

module Compile_native = Compile (Native)
module Compile_wide = Compile (Wide)

(* A condition, with [slots] for its names. *)
let compile_cond ~wide ctx (slots : string -> (kind * int) option) e =
  if wide then Compile_wide.cond ctx slots e else Compile_native.cond ctx slots e

(* The constant ends of a capture's range, evaluated (§5.4). *)
let eval_const ctx e = match Compile_wide.compile ctx (fun _ -> None) e with Compile_wide.CI f -> f [||] | _ -> 0L

let held ~wide (c : capinfo) = if not c.is_int then E.Text else if wide then E.Wide else E.Native

let clamp (lo, hi) =
  let c v = if fits_int v then Int64.to_int v else if Int64.compare v 0L < 0 then min_int else max_int in
  (c lo, c hi)

(* ── patterns: expansion and automata (§5.5) ── *)

let rec expand ctx b (actions : (int, E.action) Hashtbl.t) ~(own : string -> capinfo option) ~(on_own : int -> capinfo -> unit)
    (x : pat) : Auto.x =
  let ex = expand ctx b actions ~own ~on_own in
  match x.p with
  | PStr s -> Auto.XSeq (List.map (fun c -> Auto.position b (Cset.single c)) (code_points s))
  | PRange (a, z) -> Auto.position b (range_set x.ppos a z)
  | PRef n -> (
      match find ctx n with
      | Some (DPat pi) ->
          let own' n = List.find_opt (fun c -> c.cname = n) pi.own_caps in
          if pi.has_conds then begin
            let caps = ref [] in
            Auto.tag b
              (fun _ -> ())
              (fun () -> expand ctx b actions ~own:own' ~on_own:(fun t c -> caps := (t, c.cslot, held ~wide:pi.pwide c) :: !caps) pi.pd.pbody)
            |> fun tagged ->
            (match tagged with
            | Auto.XTag (t, _) ->
                Hashtbl.replace actions t
                  (E.Use { slots = List.length pi.own_caps; caps = List.rev !caps; uconds = pi.ucompiled })
            | _ -> ());
            tagged
          end
          else expand ctx b actions ~own:own' ~on_own:(fun _ _ -> ()) pi.pd.pbody
      | _ -> Auto.position b (Option.value (set_of ctx n) ~default:[]))
  | PSeq l -> Auto.XSeq (List.map ex l)
  | PAlt l -> Auto.XAlt (List.map ex l)
  | POpt y -> Auto.XOpt (ex y)
  | PStar y -> Auto.XStar (ex y)
  | PParen y -> ex y
  | PCount (y, n, m) ->
      let copies = List.init n (fun _ -> ex y) in
      let rest =
        match m with
        | None -> Auto.XStar (ex y)
        | Some m ->
            let rec opts k = if k <= 0 then Auto.XEps else Auto.XOpt (Auto.XSeq [ ex y; opts (k - 1) ]) in
            opts (m - n)
      in
      Auto.XSeq (copies @ [ rest ])
  | PCap (n, y, _) ->
      let info = own n in
      Auto.tag b
        (fun t ->
          Hashtbl.replace actions t (E.Capture (match info with Some c -> Option.map clamp c.crange | None -> None));
          Option.iter (on_own t) info)
        (fun () -> ex y)

(* The automaton of a pattern and the actions of its tags; `rule-invalid`
   when it is ambiguous. *)
let automaton ctx ?(seen = fun _ -> true) ~wide ~(own : capinfo list) (x : pat) :
    Auto.auto * E.action array * (int * int * E.held) list =
  let b = Auto.builder () in
  let actions = Hashtbl.create 8 in
  let visible = ref [] in
  let tree =
    expand ctx b actions
      ~own:(fun n -> List.find_opt (fun c -> c.cname = n) own)
      ~on_own:(fun t c -> if seen c.cname then visible := (t, c.cslot, held ~wide c) :: !visible)
      x
  in
  let a = try Auto.build b tree with Auto.Ambiguous -> invalid x.ppos "an ambiguous pattern: some text has two readings" in
  if Auto.ambiguous a then invalid x.ppos "an ambiguous pattern: some text has two readings";
  let acts = Array.init a.ntags (fun t -> match Hashtbl.find_opt actions t with Some act -> act | None -> E.Capture None) in
  (a, acts, List.rev !visible)

(* ── definitions ── *)

let define ctx p name d =
  if Hashtbl.mem ctx.defs name then invalid p ("the name " ^ name ^ " is defined twice");
  Hashtbl.replace ctx.defs name d

let load_chars ctx (cd : charsdef) =
  if Hashtbl.mem ctx.defs cd.cname then invalid cd.cdpos ("the name " ^ cd.cname ^ " is defined twice");
  let runs = ref 0 in
  let sets =
    List.map
      (fun (it : citem) ->
        let s =
          match it.ci with
          | CChar s -> ( match code_points s with [ c ] -> Cset.single c | _ -> invalid it.cipos "a character set's item is one character")
          | CRange (a, b) -> range_set it.cipos a b
          | CName n -> ( match set_of ctx n with Some s -> s | None -> invalid it.cipos (Error.quote n ^ " is no character set defined before"))
        in
        runs := !runs +! Array.length s;
        if !runs > max_chars_runs then too_large cd.cdpos "character set expands to more than 4096 runs";
        s)
      cd.items
  in
  let set = Cset.union_all sets in
  define ctx cd.cdpos cd.cname (DChars set)

let load_fn ctx (fd : fndef) =
  if Hashtbl.mem ctx.defs fd.fname then invalid fd.fpos ("the name " ^ fd.fname ^ " is defined twice");
  let params = List.map fst fd.params in
  List.iteri
    (fun i (p, pp) -> if List.exists (fun (q, _) -> q = p) (List.filteri (fun j _ -> j < i) fd.params) then invalid pp ("the parameter " ^ p ^ " twice"))
    fd.params;
  (* the body: its parameters, functions defined before, literals written in it (§6.4) *)
  let rec body (e : expr) =
    match e.e with
    | ENum _ | EStr _ -> ()
    | EName n -> if not (List.mem n params) then invalid e.epos (Error.quote n ^ " is no parameter of " ^ fd.fname)
    | EParen x | ENeg x | ENot x -> body x
    | EIf (a, b, c) | ERange (a, b, c) -> body a; body b; body c
    | EOr l | EAnd l -> List.iter body l
    | ECmp (_, a, b) -> body a; body b
    | ESet (a, _) -> body a
    | EChain (x, ops) ->
        body x;
        ignore
          (List.fold_left
             (fun acc_lit (op, y) ->
               body y;
               (match op with
               | Mul -> if not (acc_lit || is_lit y) then invalid y.epos "* takes a number literal written on one side"
               | Div | Mod -> ( match y.e with ENum l when l.digits <> "0" -> () | _ -> invalid y.epos "div and mod take a positive number literal")
               | Add | Sub -> ());
               false)
             (is_lit x) ops)
    | ELen l -> if List.length l <> 1 then invalid e.epos "len takes one argument"; List.iter body l
    | EHas _ | EDefault _ -> invalid e.epos "has and ?? apply to captures, which a function's body doesn't see"
    | ECall (g, args) -> (
        match find ctx g with
        | Some (DFn gi) ->
            if List.length args <> gi.arity then invalid e.epos (Printf.sprintf "%s takes %d arguments" g gi.arity);
            List.iter body args
        | _ -> invalid e.epos (Error.quote g ^ " is no function defined before"))
  in
  body fd.body;
  if List.length params > max_fn_params then too_large fd.fpos "more than 32 parameters on a function";
  calls fd.body (fun g -> Hashtbl.replace ctx.called g ());
  let n_base, uses = enodes ctx params fd.body in
  let d_base, ps = edepth ctx params fd.body in
  define ctx fd.fpos fd.fname
    (DFn
       {
         fd;
         arity = List.length params;
         n_base;
         uses;
         d_base;
         dpar = Array.map (max 0) ps;
         kinds = None;
         ivals = Hashtbl.create 4;
       })

let caps_vars caps n = Option.map (fun c -> Cap c) (List.find_opt (fun c -> c.cname = n) caps)

(* A capture's range: evaluated, not empty, its ends fit 64 bits (§5.4). *)
let eval_ranges ctx (caps : capinfo list) =
  List.iter
    (fun c ->
      match c.range_exprs with
      | Some (a, b) ->
          ignore (ival ctx (fun _ -> None) [||] a);
          ignore (ival ctx (fun _ -> None) [||] b);
          let lo = eval_const ctx a and hi = eval_const ctx b in
          if Int64.compare lo hi > 0 then invalid a.epos "an empty capture range";
          c.crange <- Some (lo, hi)
      | None -> ())
    caps

let load_pattern ctx (pd : patdef) =
  (* 1. its name *)
  if Hashtbl.mem ctx.defs pd.pname then invalid pd.pdpos ("the name " ^ pd.pname ^ " is defined twice");
  (* 2. scope and kinds *)
  let caps = scope_pat ctx ~forbidden:(fun _ -> false) ~first_slot:0 pd.pbody in
  let vars = caps_vars caps in
  List.iter
    (fun (c : cond) ->
      match c.c with
      | CIs _ -> invalid c.cpos "a named pattern's conditions are expressions"
      | CExpr e ->
          if kind_of ctx vars [||] e <> KCond then invalid e.epos "a condition is of kind condition";
          opt_text text_chars c.cpos c.otherwise)
    pd.conds;
  pat_calls pd.pbody (fun g -> Hashtbl.replace ctx.called g ());
  List.iter (fun (c : cond) -> match c.c with CExpr e -> calls e (fun g -> Hashtbl.replace ctx.called g ()) | CIs _ -> ()) pd.conds;
  (* 3. size, as if used alone (§7.6) *)
  let has_conds = pd.conds <> [] in
  let m = metrics ctx pd.pbody in
  check_pattern_size ctx ~marker:has_conds pd.pbody m ~depth:m.mdepth;
  let cond_exprs = List.filter_map (fun (c : cond) -> match c.c with CExpr e -> Some e | CIs _ -> None) pd.conds in
  let condnodes = List.fold_left (fun a e -> a +! nodes ctx e) m.mcnodes cond_exprs in
  if condnodes > max_cond_nodes then too_large pd.pdpos "too many condition nodes";
  List.iter (fun e -> if depth ctx e > max_nesting then too_large e.epos "nested deeper than 128 levels") cond_exprs;
  List.iter (fun (c : cond) -> opt_text text_length c.cpos c.otherwise) pd.conds;
  charge ctx pd.pdpos m;
  (* 4. intervals *)
  ctx.wide <- false;
  eval_ranges ctx caps;
  List.iter (fun e -> ignore (ival ctx vars [||] e)) cond_exprs;
  let wide = ctx.wide in
  (* 5. ambiguity *)
  ignore (automaton ctx ~wide ~own:caps pd.pbody);
  let cvars n = Option.map (fun c -> ((if c.is_int then KInt else KText), c.cslot)) (List.find_opt (fun c -> c.cname = n) caps) in
  define ctx pd.pdpos pd.pname
    (DPat
       {
         pd;
         has_conds;
         tagged = m.mtagged || has_conds;
         positions = m.mpos;
         nodes = m.mnodes;
         runs = m.mruns;
         captures = m.mcaps +! (if has_conds then 1 else 0);
         condnodes;
         depth = m.mdepth;
         longest = m.mlongest;
         bound = min_opt (bound ctx pd.pbody) (len_bound pd.pbody pd.conds);
         nullable = nullable ctx pd.pbody;
         digits_only = digits_only ctx pd.pbody;
         own_caps = caps;
         pwide = wide;
         ucompiled = (List.map (compile_cond ~wide ctx cvars) cond_exprs, List.map (fun (c : cond) -> c.otherwise) pd.conds);
       })

(* ── types with rules ── *)

(* What a binder may bind an argument to (§4.2). *)
type arg = AScalar of kind * (int64 * int64) option | ANested of Types.rcase * Types.env | ASkip

let int_range = function
  | "Int8" -> Some (-128L, 127L)
  | "Int16" -> Some (-32768L, 32767L)
  | "Int32" -> Some (-2147483648L, 2147483647L)
  | "Int64" -> Some (Int64.min_int, Int64.max_int)
  | "UInt8" -> Some (0L, 255L)
  | "UInt16" -> Some (0L, 65535L)
  | "UInt32" -> Some (0L, 4294967295L)
  | _ -> None

let classify (e : Types.rexpr) : arg =
  match e with
  | Types.Builtin (Types.BString, _) -> AScalar (KText, None)
  | Builtin (BBytes, _) -> AScalar (KBytes, None)
  | Builtin (BInt k, _) -> (
      match int_range k.iname with
      | Some r -> AScalar (KInt, Some r)
      | None -> AScalar (KCmp (if k.iname = "UInt64" then CUInt64 else CInt), None))
  | Builtin (BFloat32, _) -> AScalar (KCmp CF32, None)
  | Builtin (BFloat64, _) -> AScalar (KCmp CF64, None)
  | Builtin (BDecimal, _) -> AScalar (KCmp CDec, None)
  | Ref (d, []) -> (
      (* defined directly: a closed variant written without parentheses (§4.2) *)
      match d.body with
      | Types.Var v when v.vclosed && not d.paren -> (
          match Types.flat_cases v Types.empty_env with [ (c, env) ] -> ANested (c, env) | _ -> ASkip)
      | _ -> ASkip)
  | _ -> ASkip

let rec fill_args (fills : (Decoded.t -> E.frame -> bool) array) f i = function
  | [] -> i = Array.length fills
  | v :: rest -> i < Array.length fills && fills.(i) v f && fill_args fills f (i + 1) rest

(* A binder against its case: the names it binds with their kinds, and how
   the frame is filled from a value's arguments. *)
let rec fit_binder ~(wide : bool ref) (b : binder) (c : Types.rcase) (names : (string * var) list ref) (next_slot : int ref) :
    Decoded.t list -> E.frame -> bool =
  let args = c.cargs in
  let subs = Option.value b.subs ~default:[] in
  if List.length subs <> List.length args then invalid b.bpos (Printf.sprintf "the case %s has %d arguments" c.tag (List.length args));
  let fills =
    List.map2
      (fun s a ->
        match s with
        | SSkip _ -> fun _ _ -> true
        | SName (n, p) -> (
            if List.mem_assoc n !names then invalid p ("the name " ^ n ^ " is bound twice");
            match classify a with
            | AScalar (k, r) ->
                let slot = !next_slot in
                incr next_slot;
                names := (n, Binder (k, r, slot)) :: !names;
                (* the argument's value, or Absent when it doesn't fit *)
                let rec conv (v : Decoded.t) : E.value =
                  match (k, v) with
                  | _, Decoded.Hosted (_, y) -> conv y
                  | KText, Str s -> E.T s
                  | KBytes, Byt s -> E.B s
                  | KInt, Int s -> (
                      match Int64.of_string_opt s with
                      | Some x when !wide || not (fits_int x) -> E.L x
                      | Some x -> E.I (Int64.to_int x)
                      | None -> E.Absent)
                  | KCmp (CInt | CUInt64), Int s -> E.N (E.Big s)
                  | KCmp CDec, Dec s -> E.N (E.Dec s)
                  | KCmp (CF32 | CF64), Float (x, _) -> E.N (E.Flt x)
                  | _ -> E.Absent
                in
                fun v f -> ( match conv v with E.Absent -> false | x -> f.(slot) <- x; true)
            | _ -> invalid p ("the argument bound to " ^ n ^ " is of a type a rule can't read: skip it with _"))
        | SBind b2 -> (
            match classify a with
            | ANested (c2, _) when c2.tag = b2.btag ->
                let inner = fit_binder ~wide b2 c2 names next_slot in
                let rec go (v : Decoded.t) f =
                  match v with
                  | Decoded.Hosted (_, y) -> go y f
                  | Case (t, xs, _) when t = c2.tag -> inner xs f
                  | _ -> false
                in
                go
            | _ -> invalid b2.bpos ("the argument isn't a type with the one case " ^ b2.btag)))
      subs args
  in
  let fills = Array.of_list fills in
  fun values f -> fill_args fills f 0 values

type type_input = {
  adef : Schema_ast.def;
  tdef : Types.def;
}

let load_type ctx ~runner ~(local : string -> Schema_ast.def option) ~(is_prelude : string -> bool) ~(duplicate : bool)
    (t : type_input) (r : rule) : E.rule =
  let a = t.adef in
  (* 1. place *)
  if duplicate then invalid a.typos ("the type " ^ a.name ^ " is defined twice");
  let direct = (match a.body with Schema_ast.Variant _ -> true | _ -> false) && not a.paren in
  if not direct then invalid r.bypos "a rule stands only on a variant written directly as the type";
  if a.params <> [] then invalid r.bypos "a rule on a type with parameters";
  if r.clauses = [] then invalid r.bypos "by without a clause";
  if not (List.exists (fun x -> x.ok) r.examples) then invalid r.bypos "a rule without an ok example";
  if not (List.exists (fun x -> not x.ok) r.examples) then invalid r.bypos "a rule without a bad example";
  if runner then begin
    (* the types the shape reaches are the file's (Appendix A) *)
    let seen = Hashtbl.create 8 in
    let rec reach (ty : Schema_ast.ty) =
      match ty with
      | Schema_ast.Name (n, p, args) -> name n p; List.iter reach args
      | Param _ -> ()
      | Record rc -> List.iter (function Schema_ast.Field f -> reach f.fty | FSpread s -> name s.sname s.spos) rc.members
      | Variant v -> List.iter (function Schema_ast.Case c -> List.iter reach c.args | VSpread s -> name s.sname s.spos) v.alts
    and name n p =
      if not (Hashtbl.mem seen n) then begin
        Hashtbl.replace seen n ();
        match local n with
        | Some d -> reach d.body
        | None -> if not (is_prelude n) then invalid p ("the type " ^ n ^ " is not defined in this file")
      end
    in
    reach a.body
  end;
  let own_cases =
    match t.tdef.body with
    | Types.Var v -> List.filter_map (function Types.RCase c -> Some c | RVSpread _ -> None) v.alts
    | _ -> []
  in
  let tag_clauses = List.filter (function Tag _ -> true | Case _ -> false) r.clauses in
  if List.length tag_clauses > 1 then invalid r.bypos "two tag clauses";
  let seen_cases = Hashtbl.create 4 in
  let bound_clauses =
    List.map
      (function
        | Tag (pt, o, p) -> `Tag (pt, o, p)
        | Case (b, conds, p) -> (
            if Hashtbl.mem seen_cases b.btag then invalid b.bpos ("two clauses for the case " ^ b.btag);
            Hashtbl.replace seen_cases b.btag ();
            match List.find_opt (fun (c : Types.rcase) -> c.tag = b.btag) own_cases with
            | None -> invalid b.bpos ("the type has no case " ^ b.btag ^ " of its own")
            | Some c ->
                let names = ref [] and next = ref 0 and wide = ref false in
                let bind = fit_binder ~wide b c names next in
                `Case (b, conds, p, bind, List.rev !names, !next, wide)))
      r.clauses
  in
  (* 2. scope and kinds *)
  let note_calls e = calls e (fun g -> Hashtbl.replace ctx.called g ()) in
  text_chars r.bypos r.by;
  let scoped =
    List.map
      (function
        | `Tag (pt, o, p) ->
            let caps = scope_pat ctx ~forbidden:(fun _ -> false) ~first_slot:0 pt in
            pat_calls pt (fun g -> Hashtbl.replace ctx.called g ());
            opt_text text_chars p o;
            `Tag (pt, o, p, caps)
        | `Case (b, conds, p, bind, names, nslots, wide) ->
            let vars = ref names and slots = ref nslots in
            let lookup n = List.assoc_opt n !vars in
            let steps =
              List.map
                (fun (c : cond) ->
                  match c.c with
                  | CIs (s, pt) ->
                      (match lookup s with
                      | Some (Binder (KText, _, _)) -> ()
                      | _ -> invalid c.cpos ("is stands on a binder name of a String, not " ^ s));
                      let caps = scope_pat ctx ~forbidden:(fun n -> List.mem_assoc n !vars) ~first_slot:!slots pt in
                      pat_calls pt (fun g -> Hashtbl.replace ctx.called g ());
                      slots := !slots + List.length caps;
                      vars := List.rev_append (List.map (fun cp -> (cp.cname, Cap cp)) caps) !vars;
                      opt_text text_chars c.cpos c.otherwise;
                      `Is (c, s, pt, caps)
                  | CExpr e ->
                      let snapshot = !vars in
                      if kind_of ctx (fun n -> List.assoc_opt n snapshot) [||] e <> KCond then invalid e.epos "a condition is of kind condition";
                      opt_text text_chars c.cpos c.otherwise;
                      note_calls e;
                      `Expr (c, e, snapshot))
                conds
            in
            `Case (b, p, bind, steps, !vars, !slots, wide))
      bound_clauses
  in
  (* 3. size *)
  let is_size pt ~depth_extra =
    let m = metrics ctx pt in
    check_pattern_size ctx ~marker:false pt m ~depth:(m.mdepth + depth_extra);
    charge ctx pt.ppos m;
    m
  in
  text_length r.bypos r.by;
  List.iter
    (function
      | `Tag (pt, o, p, _) ->
          let m = is_size pt ~depth_extra:0 in
          if m.mcnodes > max_cond_nodes then too_large p "too many condition nodes";
          opt_text text_length p o
      | `Case (b, p, _, steps, _, _, _) ->
          let rec bdepth (bi : binder) =
            match bi.subs with
            | None -> 0
            | Some ss -> List.fold_left (fun acc -> function SBind inner -> max acc (1 + bdepth inner) | _ -> acc) 0 ss
          in
          if bdepth b > max_nesting then too_large b.bpos "binder nested deeper than 128 levels";
          let is_count = ref 0 in
          let total =
            List.fold_left
              (fun acc -> function
                | `Is ((c : cond), _, pt, _) ->
                    incr is_count;
                    if !is_count > max_is_per_clause then too_large c.cpos "more than 256 'is' conditions in one clause";
                    let m = is_size pt ~depth_extra:0 in
                    opt_text text_length c.cpos c.otherwise;
                    acc +! m.mcnodes
                | `Expr ((c : cond), e, _) ->
                    if depth ctx e > max_nesting then too_large e.epos "nested deeper than 128 levels";
                    opt_text text_length c.cpos c.otherwise;
                    acc +! nodes ctx e)
              0 steps
          in
          if total > max_cond_nodes then too_large p "too many condition nodes")
    scoped;
  let oks = List.length (List.filter (fun x -> x.ok) r.examples) in
  if oks > max_examples || List.length r.examples - oks > max_examples then too_large r.bypos "more than 64 examples of one kind";
  (* 4. intervals *)
  List.iter
    (function
      | `Tag (_, _, _, caps) -> eval_ranges ctx caps
      | `Case (_, _, _, steps, _, _, wide) ->
          (* the clause's integers: OCaml's own if every interval fits them *)
          ctx.wide <- false;
          List.iter
            (function
              | `Is (_, _, _, caps) -> eval_ranges ctx caps
              | `Expr (_, e, vars) -> ignore (ival ctx (fun n -> List.assoc_opt n vars) [||] e))
            steps;
          wide := ctx.wide)
    scoped;
  (* 5. patterns *)
  let built =
    List.map
      (function
        | `Tag (pt, o, p, caps) ->
            let auto, actions, _ = automaton ctx ~wide:false ~own:caps pt in
            if not (Auto.only_tags auto) then invalid pt.ppos "a tag clause's pattern accepts more than tags";
            (* its captures are seen by no one: only their ranges count *)
            `Tag ({ E.auto; bound = None; actions; visible = [] }, o, p)
        | `Case (b, p, bind, steps, vars, slots, wide) ->
            let all_conds = List.filter_map (function `Is (c, _, _, _) | `Expr (c, _, _) -> Some c) steps in
            (* the captures a condition names: only these are kept in the frame *)
            let named = Hashtbl.create 8 in
            let rec names (e : expr) =
              match e.e with
              | EName n | EDefault (n, _) -> Hashtbl.replace named n ()
              | ENum _ | EStr _ -> ()
              | EParen x | ENeg x | ENot x -> names x
              | EIf (a, b, c) | ERange (a, b, c) -> names a; names b; names c
              | EOr l | EAnd l | ELen l | EHas l | ECall (_, l) -> List.iter names l
              | ECmp (_, a, b) -> names a; names b
              | ESet (a, _) -> names a
              | EChain (x, ops) -> names x; List.iter (fun (_, y) -> names y) ops
            in
            List.iter (function `Expr (_, e, _) -> names e | `Is _ -> ()) steps;
            let steps =
              List.map
                (function
                  | `Is (c, s, pt, caps) ->
                      let auto, actions, visible = automaton ctx ~seen:(Hashtbl.mem named) ~wide:!wide ~own:caps pt in
                      let bnd = min_opt (bound ctx pt) (len_bound pt all_conds) in
                      `Is (c, s, { E.auto; bound = bnd; actions; visible })
                  | `Expr (c, e, vs) -> `Expr (c, e, vs))
                steps
            in
            `Case (b, p, bind, steps, vars, slots, wide))
      scoped
  in
  (* 6. examples *)
  List.iter
    (fun (x : example) ->
      let fits = try Result.is_ok (Decode.decode_value ~rules:false t.tdef x.value) with _ -> false in
      if not fits then invalid x.xpos "an example that is not a value of the type's shape")
    r.examples;
  (* compiled *)
  let tag_clause = ref None and clauses = ref [] in
  List.iter
    (function
      | `Tag (m, o, _) -> tag_clause := Some { E.tmatch = m; totherwise = o }
      | `Case ((b : binder), _, bind, steps, vars, slots, wide) ->
          let slot_vars n =
            match List.assoc_opt n vars with
            | Some (Binder (k, _, i)) -> Some (k, i)
            | Some (Cap c) -> Some ((if c.is_int then KInt else KText), c.cslot)
            | _ -> None
          in
          let float_slots e =
            let acc = ref [] in
            let rec walk (e : expr) =
              match e.e with
              | EName n -> ( match List.assoc_opt n vars with Some (Binder (KCmp (CF32 | CF64), _, i)) -> acc := i :: !acc | _ -> ())
              | ENum _ | EStr _ | EDefault _ -> ()
              | EParen x | ENeg x | ENot x -> walk x
              | EIf (a, b, c) | ERange (a, b, c) -> walk a; walk b; walk c
              | EOr l | EAnd l | ELen l | EHas l | ECall (_, l) -> List.iter walk l
              | ECmp (_, a, b) -> walk a; walk b
              | ESet (a, _) -> walk a
              | EChain (x, ops) -> walk x; List.iter (fun (_, y) -> walk y) ops
            in
            walk e;
            !acc
          in
          let steps =
            List.map
              (function
                | `Is ((c : cond), s, m) -> (
                    match List.assoc_opt s vars with
                    | Some (Binder (_, _, i)) -> E.Is (i, m, c.otherwise)
                    | _ -> E.Is (0, m, c.otherwise))
                | `Expr ((c : cond), e, _) ->
                    E.Cond (compile_cond ~wide:!wide ctx slot_vars e, float_slots e, Option.value c.otherwise ~default:E.no_hold))
              steps
          in
          clauses := (b.btag, { E.slots; bind; steps }) :: !clauses)
    built;
  { E.tag_clause = !tag_clause; clauses = List.rev !clauses }

(* ── a file ── *)

type file_rules = (string * E.rule) list

(* Loads the rules of a file: [types] are its types in source order, each
   with its checked definition. In a [runner] (Appendix A), a type defined
   twice is `rule-invalid`, and so is a type with a rule whose shape reaches
   a type the file doesn't define. *)
let load ?(budget = ref 0) ~runner ~(is_prelude : string -> bool) (types : (Schema_ast.def * Types.def) list) (tops : top list) : file_rules
    =
  let has_rules = tops <> [] || List.exists (fun ((d : Schema_ast.def), _) -> d.rule <> None) types in
  if not has_rules then []
  else begin
    let ctx = { defs = Hashtbl.create 16; called = Hashtbl.create 16; wide = false; budget } in
    let local n = Option.map fst (List.find_opt (fun ((d : Schema_ast.def), _) -> d.name = n) types) in
    let items =
      List.map (fun ((d : Schema_ast.def), td) -> (d.seq, `Type (d, td))) types
      @ List.map (function (Fn (_, i) | Pattern (_, i) | Chars (_, i)) as t -> (i, `Top t)) tops
      |> List.sort (fun (a, _) (b, _) -> compare a b)
    in
    let type_names = Hashtbl.create 16 in
    let out = ref [] in
    List.iter
      (function
        | _, `Type ((d : Schema_ast.def), td) ->
            let duplicate = runner && Hashtbl.mem type_names d.name in
            Hashtbl.replace type_names d.name ();
            (match d.rule with
            | None -> if duplicate then invalid d.typos ("the type " ^ d.name ^ " is defined twice")
            | Some r ->
                let compiled = load_type ctx ~runner ~local ~is_prelude ~duplicate { adef = d; tdef = td } r in
                td.Types.lang_rule <- Some (E.check compiled);
                out := (d.name, compiled) :: !out)
        | _, `Top (Chars (cd, _)) -> load_chars ctx cd
        | _, `Top (Fn (fd, _)) -> load_fn ctx fd
        | _, `Top (Pattern (pd, _)) -> load_pattern ctx pd)
      items;
    List.iter
      (function
        | Fn (fd, _) -> if not (Hashtbl.mem ctx.called fd.fname) then invalid fd.fpos ("the function " ^ fd.fname ^ " is never called")
        | _ -> ())
      tops;
    List.rev !out
  end
