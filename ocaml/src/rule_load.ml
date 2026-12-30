(* Loading the rules of a schema file (rules.md §8): the definitions in
   source order, each through its steps (place, scope and kinds, size,
   intervals, patterns, examples), then the functions no definition calls;
   the first error is raised. What a pattern or a program costs is paid
   ([Load_cost]) before the work it stands for (§7).

   What several files take together, the steps for a character of an argument
   that nested binders reach, is summed when all are loaded ([sum_steps]). *)

open Rule_ast
open Rule_program
module Auto = Rule_auto
module Cset = Rule_auto.Cset

let ( +! ) = Load_cost.( +! )
let ( *! ) = Load_cost.( *! )

(* ── limits (§7.1) ── *)

let max_tag_operations = 32
let max_case_operations = 96
let max_steps = 64
let max_digits = 18

(* An `is` and its tags are operations. *)
let () = assert (max_case_operations - 1 <= Auto.max_tags)

(* ── patterns, as counted (§7.3) ── *)

(* A capture written in a pattern (§5.4). *)
type capture = {
  cname : string;
  place : int;  (** among the captures of its pattern *)
  integer : (flat * flat) option;  (** the ends of its range *)
  may_be_absent : bool;
  cpos : pos;
  mutable range : int64 * int64;  (** worked out in the step of size *)
}

(* What is known of a pattern without expanding it. *)
type sum = {
  nodes : int;
  positions : int;
  runs : int;
  operations : int;
      (** of its captures, their ranges, and its uses of named patterns with
          conditions, without the conditions' own (§7.4) *)
  entries : int;  (** of the ranges and conditions of the named patterns it uses (§7.2) *)
  longest : int option;  (** the characters of its longest text *)
  bound : int option;  (** those of the length first (§9.2) *)
  tagged : bool;  (** it has captures or conditions, also through named patterns *)
  digits : bool;  (** it reads digits only, as written *)
  empty : bool;  (** it accepts the empty text *)
}

type condition = { expr : flat; otherwise : string option; pos : pos }

type named = {
  name : string;
  sum : sum;  (** as a reference to it counts *)
  captures : capture list;
  conditions : condition list;
  expansion : tag Auto.expansion;
}

and tag = Capture of capture | Named of named

type def = Set of Cset.t | Pattern of named | Function of fn

(* A use of a pattern for the compile report (test-suite/rules/formats.md, Appendix B). *)
type use = { counted : sum; width : int }

type ctx = {
  defs : (string, def) Tbl.t;  (** the character sets, patterns and functions so far, by name *)
  literals : literals;
  cost : Load_cost.t;
  mutable functions : (fn * pos) list;  (** the last first *)
  mutable uses : (string * use) list;  (** the named patterns' own, the last first *)
  mutable later : (string * pos) option;  (** the first error of the step of intervals *)
}

let pairs s = s.positions *! (s.positions +! s.runs)
let both f a b = match (a, b) with Some x, Some y -> Some (f x y) | _ -> None
let least a b = match (a, b) with Some x, Some y -> Some (min x y) | None, x | x, None -> x
let times n x = if n = 0 then Some 0 else Option.map (( *! ) n) x

let leaf =
  { nodes = 1; positions = 0; runs = 0; operations = 0; entries = 0; longest = Some 0; bound = Some 0; tagged = false; digits = true; empty = true }

let one_character set =
  { leaf with positions = 1; runs = List.length set; longest = Some 1; bound = Some 1; digits = Cset.within set Cset.digit; empty = false }

(* ── characters ── *)

let code_points s =
  let rec go i = if i >= String.length s then [] else Utf8.decode s i :: go (i + Utf8.length_of_lead (Char.code s.[i])) in
  go 0

(* The one character of a string, if it has one: a long string is not read. *)
let one_code_point s = if String.length s = 0 || String.length s > 4 then None else match code_points s with [ c ] -> Some c | _ -> None

let builtin_set = function
  | "digit" -> Some Cset.digit
  | "upper" -> Some Cset.upper
  | "lower" -> Some Cset.lower
  | "alpha" -> Some Cset.alpha
  | "alnum" -> Some Cset.alnum
  | _ -> None

let set_of ctx n = match builtin_set n with Some s -> Some s | None -> ( match Tbl.find_opt ctx.defs n with Some (Set s) -> Some s | _ -> None)

(* "a".."f" (§5.1): one code point each, of one class, not reversed. *)
let range_set p a b =
  let class_of c =
    if c >= 48 && c <= 57 then 0 else if c >= 97 && c <= 122 then 1 else if c >= 65 && c <= 90 then 2 else if c >= 128 then 3 else -1
  in
  match (one_code_point a, one_code_point b) with
  | Some x, Some y ->
      if class_of x < 0 || class_of x <> class_of y then
        invalid p "a range's ends are both digits, lowercase or uppercase ASCII letters, or both outside ASCII";
      if x > y then invalid p "a reversed range of characters";
      Cset.range x y
  | _ -> invalid p "a range's ends are one character each"

(* ── scopes ── *)

let function_named ctx n = match Tbl.find_opt ctx.defs n with Some (Function f) -> Some f | _ -> None

let names ctx ?(variable = fun _ -> None) ?(parameter = fun _ -> None) () =
  { Rule_program.literals = ctx.literals; variable; parameter; fn = function_named ctx }

(* The scope and kinds of a condition, or of an end of a range (§8.2). *)
let expression ctx ?variable ~want (e : expr) =
  let f = flatten (names ctx ?variable ()) e in
  if kind_of ctx.cost f <> want then invalid e.epos (if want = Condition then "a condition is of kind condition" else "a capture's range is of integers");
  f

let check_text p = function
  | Some s when not (plain_text s) -> invalid p "a text holds a control or bidirectional character, U+2028 or U+2029"
  | Some s when blank_text s -> invalid p "an empty text: it holds at least one character other than a space"
  | _ -> ()

let check_length p = function Some s when long_text s -> too_large p (Printf.sprintf "a text longer than %d characters" max_text) | _ -> ()

(* The captures found in a pattern, the last first, and the first of too many
   digits, an error of the step after (§8.2). *)
type found = { mutable list : capture list; mutable count : int; mutable too_long : pos option; taken : (string, unit) Tbl.t }

let nothing_found taken = { list = []; count = 0; too_long = None; taken }

(* Checks the scope and kinds of a pattern and sums it up. It recurses as deep
   as the pattern nests as written, at most 128 levels (§7.6). *)
let rec summarize ctx found ~repeated ~optional (x : pat) : sum =
  Load_cost.step ctx.cost 1;
  let go = summarize ctx found ~repeated in
  match x.p with
  | PStr s ->
      let n = Utf8.length s in
      { leaf with nodes = 1 + n; positions = n; runs = n; longest = Some n; bound = Some n; digits = String.for_all (fun c -> c >= '0' && c <= '9') s; empty = n = 0 }
  | PRange (a, b) -> one_character (range_set x.ppos a b)
  | PRef n -> (
      match (set_of ctx n, Tbl.find_opt ctx.defs n) with
      | Some s, _ -> one_character s
      | None, Some (Pattern p) ->
          if repeated && p.sum.tagged then invalid x.ppos ("the pattern " ^ n ^ " has captures or conditions, inside a repetition");
          p.sum
      | _ -> invalid x.ppos (quote n ^ " is no character set or pattern defined before"))
  | PSeq l -> join { leaf with nodes = 1 } (List.map (go ~optional) l) ~empty:( && ) ~length:(both ( +! ))
  | PAlt l -> (
      match List.map (go ~optional:true) l with
      | first :: _ as sums ->
          join { leaf with longest = first.longest; bound = first.bound; empty = first.empty } sums ~empty:( || ) ~length:(both max)
      | [] -> leaf)
  | PParen y -> go ~optional y
  | POpt y -> let s = go ~optional:true y in { s with nodes = s.nodes +! 1; empty = true }
  | PStar y ->
      let s = summarize ctx found ~repeated:true ~optional y in
      starred { s with nodes = s.nodes +! 1; empty = true }
  | PCount (_, n, Some m) when m < n -> invalid x.ppos "a reversed count"
  | PCount (y, n, m) -> (
      let s = summarize ctx found ~repeated:true ~optional y in
      let copies = match m with Some m -> max 1 m (* p*0 counts like p*1 *) | None -> n +! 1 in
      let s' = { s with positions = copies *! s.positions; runs = copies *! s.runs; empty = s.empty || n = 0 } in
      match m with
      | Some m -> { s' with nodes = 1 +! (copies *! s.nodes) +! (m - n); longest = times m s.longest; bound = times m s.bound }
      | None -> starred { s' with nodes = 2 +! (copies *! s.nodes) })
  | PCap (name, y, range) ->
      if repeated then invalid x.ppos "a capture inside a repetition";
      if Tbl.mem found.taken name then invalid x.ppos ("the name " ^ name ^ " is bound twice");
      Tbl.replace found.taken name ();
      let place = found.count in
      found.count <- place + 1;
      let s = go ~optional y in
      let ends (a, b) =
        if (not s.digits) || s.empty then invalid x.ppos "an integer capture reads digits only, and not the empty text";
        (match s.longest with Some n when n <= max_digits -> () | _ -> if found.too_long = None then found.too_long <- Some x.ppos);
        (expression ctx ~want:Integer a, expression ctx ~want:Integer b)
      in
      let integer = Option.map ends range in
      found.list <- { cname = name; place; integer; may_be_absent = optional; cpos = x.ppos; range = (0L, 0L) } :: found.list;
      { s with nodes = s.nodes +! 1; operations = (s.operations +! if integer = None then 1 else 2); tagged = true }

and join start sums ~empty ~length =
  List.fold_left
    (fun a s ->
      {
        nodes = a.nodes +! s.nodes;
        positions = a.positions +! s.positions;
        runs = a.runs +! s.runs;
        operations = a.operations +! s.operations;
        entries = a.entries +! s.entries;
        longest = length a.longest s.longest;
        bound = length a.bound s.bound;
        tagged = a.tagged || s.tagged;
        digits = a.digits && s.digits;
        empty = empty a.empty s.empty;
      })
    start sums

(* Repeated without end, only an empty text has a longest. *)
and starred s =
  let longest = if s.longest = Some 0 then Some 0 else None in
  { s with longest; bound = longest }

(* A pattern as written, summed up, and its captures in order. *)
let sum_pattern ctx taken p =
  let found = nothing_found taken in
  let s = summarize ctx found ~repeated:false ~optional:false p in
  (s, List.sort (fun a b -> Int.compare a.place b.place) found.list, found.too_long)

(* The bounds that conditions written exactly `len(name) <= n` give (§9.2),
   the smallest by name, looked up once for each `is` and named pattern. *)
let length_bounds (conds : cond list) =
  let t = Tbl.create 4 in
  List.iter
    (fun (c : cond) ->
      match c.c with
      | CExpr { e = ECmp (Le, { e = ELen [ { e = EName n; _ } ]; _ }, { e = ENum { digits; fraction = None }; _ }); _ } ->
          let bound = if String.length digits > 15 then Load_cost.sat else int_of_string digits in
          Tbl.replace t n (match Tbl.find_opt t n with Some b -> min b bound | None -> bound)
      | _ -> ())
    conds;
  t

let bound_of (p : pat) sum bounds = match p.p with PCap (n, _, _) -> least sum.bound (Tbl.find_opt bounds n) | _ -> sum.bound

(* The expansion of a pattern (§5.5), paid for before. *)
let rec expand ctx captures (x : pat) : tag Auto.expansion =
  Load_cost.step ctx.cost 1;
  let go = expand ctx captures in
  let all f start l = List.fold_left (fun a y -> f a (go y)) start l in
  match x.p with
  | PStr s ->
      Load_cost.step ctx.cost (String.length s);
      List.fold_left (fun a c -> Auto.seq a (Auto.position (Cset.single c))) Auto.nothing (List.of_seq (code_points_seq s))
  | PRange (a, b) -> Auto.position (range_set x.ppos a b)
  | PRef n -> (
      match (set_of ctx n, Tbl.find_opt ctx.defs n) with
      | Some s, _ -> Auto.position s
      | None, Some (Pattern p) -> if p.conditions = [] then Auto.closed p.expansion else Auto.use (Named p) p.expansion
      | _ -> assert false)
  | PSeq l -> all Auto.seq Auto.nothing l
  | PAlt (first :: l) -> all Auto.alt (go first) l
  | PAlt [] -> Auto.nothing
  | PParen y -> go y
  | POpt y -> Auto.opt (go y)
  | PStar y -> Auto.star (go y)
  | PCount (_, _, Some 0) -> Auto.nothing
  | PCount (y, n, m) ->
      let one = go y in
      if one.positions > 0 then Load_cost.step ctx.cost (Option.value m ~default:n);
      Auto.count one n m
  | PCap (n, y, _) -> Auto.capture (Capture (Tbl.find_opt captures n |> Option.get)) (go y)

and code_points_seq s =
  Seq.unfold (fun i -> if i >= String.length s then None else Some (Utf8.decode s i, i + Utf8.length_of_lead (Char.code s.[i]))) 0

let expansion ctx captures p =
  let by_name = Tbl.create 4 in
  List.iter (fun c -> Tbl.replace by_name c.cname c) captures;
  expand ctx by_name p

let builder ctx =
  new_builder ~literals:ctx.literals ~cost:ctx.cost ~later:(fun why pos -> if ctx.later = None then ctx.later <- Some (why, pos))

(* The step of intervals: its first error, noted while the size was found. *)
let check_later ctx = Option.iter (fun (why, pos) -> invalid pos why) ctx.later

(* Pays for the ranges of a pattern's own integer captures, and works them
   out. *)
let work_out_ranges ctx captures =
  List.iter
    (fun c ->
      Option.iter
        (fun (a, b) ->
          let end_ (f : flat) =
            Load_cost.pay ctx.cost c.cpos f.size;
            let b = builder ctx in
            let v = compile b f (fun _ -> assert false) in
            check_integer b c.cpos v;
            Option.value v.known ~default:0L
          in
          let lo = end_ a in
          let hi = end_ b in
          if Int64.compare lo hi > 0 && ctx.later = None then ctx.later <- Some ("an empty range", c.cpos);
          c.range <- (lo, hi))
        c.integer)
    captures

let capture_kind c = if c.integer = None then Text else Integer
let capture_value b ~owner c = captured b ~owner ~interval:c.range (capture_kind c)

(* The automaton of a pattern and its width; no text has two readings. *)
let automaton ctx pos layout =
  let step = Load_cost.step ctx.cost in
  let auto = Auto.build ~step layout in
  match Auto.width_of ~step auto with
  | Some width -> (auto, width)
  | None -> invalid pos "an ambiguous pattern: some text has two readings (rules.md §5.5)"

(* ── definitions (§8.2) ── *)

let define ctx p name d =
  if Tbl.mem ctx.defs name then invalid p ("the name " ^ name ^ " is defined twice");
  Tbl.replace ctx.defs name d

let check_new ctx p name = if Tbl.mem ctx.defs name then invalid p ("the name " ^ name ^ " is defined twice")

let load_chars ctx (d : charsdef) =
  Load_cost.enter ctx.cost d.cname;
  check_new ctx d.cdpos d.cname;
  let sets =
    List.map
      (fun (it : citem) ->
        let set =
          match it.ci with
          | CChar s -> ( match one_code_point s with Some c -> Cset.single c | None -> invalid it.cipos "a character set's item is one character")
          | CRange (a, b) -> range_set it.cipos a b
          | CName n -> ( match set_of ctx n with Some s -> s | None -> invalid it.cipos (quote n ^ " is no character set defined before"))
        in
        Load_cost.pay ctx.cost d.cdpos (List.length set);
        set)
      d.items
  in
  let runs = List.concat_map Fun.id sets in
  let n = List.length runs in
  Load_cost.step ctx.cost (n * lookup_operations n);  (* they are sorted *)
  define ctx d.cdpos d.cname (Set (Cset.of_ranges runs))

let load_fn ctx (d : fndef) =
  check_new ctx d.fpos d.fname;
  let params = Tbl.create 4 in
  List.iteri
    (fun i (p, pos) ->
      if Tbl.mem params p then invalid pos ("the parameter " ^ p ^ " twice");
      Tbl.replace params p i)
    d.params;
  let body = flatten (names ctx ~parameter:(Tbl.find_opt params) ()) d.body in
  let number = match ctx.functions with (f, _) :: _ -> f.number + 1 | [] -> 0 in
  let f = { fname = d.fname; number; arity = List.length d.params; body; kinds = None; called = false } in
  ctx.functions <- (f, d.fpos) :: ctx.functions;
  define ctx d.fpos d.fname (Function f)

(* A scope that captures are added to after their `is`. *)
type scope = { by_name : (string, variable) Tbl.t; mutable size : int }

let new_scope () = { by_name = Tbl.create 8; size = 0 }

let add_variable scope name kind ~capture ~absent =
  Tbl.replace scope.by_name name { Rule_program.place = scope.size; kind; capture; absent };
  scope.size <- scope.size + 1

let add_captures scope = List.iter (fun c -> add_variable scope c.cname (capture_kind c) ~capture:true ~absent:c.may_be_absent)

let load_condition ctx scope (c : cond) e =
  let expr = expression ctx ~variable:(Tbl.find_opt scope.by_name) ~want:Condition e in
  check_text c.cpos c.otherwise;
  { expr; otherwise = c.otherwise; pos = c.cpos }

let load_pattern ctx (d : patdef) =
  Load_cost.enter ctx.cost d.pname;
  check_new ctx d.pdpos d.pname;
  (* 2. scope and kinds *)
  let sum, captures, too_long = sum_pattern ctx (Tbl.create 4) d.pbody in
  let scope = new_scope () in
  add_captures scope captures;
  let conditions =
    List.map
      (fun (c : cond) ->
        match c.c with
        | CIs _ -> invalid c.cpos "a named pattern's conditions are expressions: an is has no place there"
        | CExpr e -> load_condition ctx scope c e)
      d.conds
  in
  (* 3. size, as if the pattern were used alone *)
  Option.iter (fun p -> too_large p (Printf.sprintf "an integer capture of more than %d digits" max_digits)) too_long;
  List.iter (fun c -> check_length c.pos c.otherwise) conditions;
  Load_cost.pay ctx.cost d.pdpos sum.nodes ~pairs:(pairs sum);
  let before = ctx.cost.entries in
  Load_cost.pay ctx.cost d.pdpos sum.entries;
  work_out_ranges ctx captures;
  let b = builder ctx in
  let values = Array.of_list (List.map (capture_value b ~owner:0) captures) in
  List.iter
    (fun c ->
      Load_cost.pay ctx.cost c.pos c.expr.size;
      ignore (compile b c.expr (Array.get values)))
    conditions;
  let entries = ctx.cost.entries - before in
  (* 4. intervals *)
  check_later ctx;
  (* 5. ambiguity *)
  let expansion = expansion ctx captures d.pbody in
  let _, width = automaton ctx d.pbody.ppos (Auto.lay_out ~step:(Load_cost.step ctx.cost) expansion) in
  ctx.uses <- (d.pname, { counted = sum; width }) :: ctx.uses;
  let sum =
    {
      sum with
      entries;
      bound = bound_of d.pbody sum (length_bounds d.conds);
      tagged = sum.tagged || conditions <> [];
      operations = (sum.operations +! if conditions = [] then 0 else 1);
    }
  in
  define ctx d.pdpos d.pname (Pattern { name = d.pname; sum; captures; conditions; expansion })

(* ── types with rules ── *)

(* A nested binder: the binder it stands in (0 the clause's own, else the
   number of a nested one, from 1), its place there, and the type it reads. *)
type nest = { inside : int; at : int; of_type : Types.def }

(* A name of a binder, and what the clause takes for each character of its
   argument (§7.5). *)
type bound = { bname : string; inside : int; at : int; kind : kind; interval : int64 * int64; mutable steps : int }

(* A condition of a clause: an `is` (a tag clause has one) or an expression. *)
type part =
  | Is_part of { subject : int; pat : pat; sum : sum; captures : capture list; otherwise : string option; pos : pos; too_long : pos option }
  | Expr_part of condition

(* What a clause takes to check, for the sums and the compile report. *)
type clause_cost = {
  tag : string option;  (** the case's, [None] for a tag clause *)
  cpos : pos;
  operations : int;
  names : bound array;
  nests : nest array;
  clause_uses : use list;
}

let int_interval = function
  | "Int8" -> Some (-128L, 127L)
  | "Int16" -> Some (-32768L, 32767L)
  | "Int32" -> Some (-2147483648L, 2147483647L)
  | "Int64" -> Some (Int64.min_int, Int64.max_int)
  | "UInt8" -> Some (0L, 255L)
  | "UInt16" -> Some (0L, 65535L)
  | "UInt32" -> Some (0L, 4294967295L)
  | _ -> None

(* The kind of a name bound to an argument, by the type as it is written
   (§4.2), with its interval. *)
let argument_kind (t : Types.ty) =
  let only c = Some (Only_compared c, (0L, 0L)) in
  match t.shape with
  | Builtin BString -> Some (Text, (0L, 0L))
  | Builtin BBytes -> Some (Bytes, (0L, 0L))
  | Builtin (BInt k) -> ( match int_interval k.iname with Some i -> Some (Integer, i) | None -> only (if k.iname = "UInt64" then Uint64 else Any_int))
  | Builtin BDecimal -> only Decimal
  | Builtin BFloat32 -> only Float32
  | Builtin BFloat64 -> only Float64
  | Array _ | Map _ -> Some (Collection, (0L, 0L))
  | _ -> None

let arguments (c : Types.case) = match c.payload with Nothing -> [] | Fields t -> [ t ] | Args l -> Array.to_list l

(* The one case of a type that a nested binder may read. *)
let one_case (t : Types.ty) =
  match t.shape with
  | Named { def; body = { shape = Variant { cases = [| c |]; _ }; _ }; _ } when def.one_place -> Some (def, c)
  | _ -> None

(* A binder against its case: the names it binds and its nested binders. It
   recurses as deep as the binder nests, at most 128 levels. *)
let fit_binder (b : binder) (c : Types.case) =
  let names = ref [] and nests = ref [] and count = ref 0 and taken = Tbl.create 8 in
  let rec fit (b : binder) c inside =
    let args = arguments c in
    let subs = Option.value b.subs ~default:[] in
    if List.compare_lengths subs args <> 0 then invalid b.bpos (Printf.sprintf "the case %s has %d arguments" (quote b.btag) (List.length args));
    List.iteri
      (fun at (sub, (t : Types.ty)) ->
        match sub with
        | SSkip _ -> ()
        | SName (n, p) -> (
            if Tbl.mem taken n then invalid p ("the name " ^ n ^ " is bound twice");
            Tbl.replace taken n ();
            match argument_kind t with
            | Some (kind, interval) -> names := { bname = n; inside; at; kind; interval; steps = 0 } :: !names
            | None -> invalid p ("the argument bound to " ^ n ^ " is of a type a rule can't read: skip it with _"))
        | SBind inner -> (
            match one_case t with
            | Some (def, c) when c.tag.text = inner.btag ->
                incr count;
                nests := { inside; at; of_type = def } :: !nests;
                fit inner c !count
            | _ -> invalid inner.bpos ("the argument isn't a type with the one case " ^ quote inner.btag)))
      (List.map2 (fun sub t -> (sub, t)) subs args)
  in
  fit b c 0;
  (taken, Array.of_list (List.rev !names), Array.of_list (List.rev !nests))

(* A clause on its way through the steps. *)
type loading = {
  clause : clause;
  tag_of_case : string option;
  position : pos;
  bound_names : bound array;
  nested : nest array;
  taken : (string, unit) Tbl.t;
  scope : scope;
  mutable parts : part list;
}

let place_clause own (clause : clause) =
  let start tag_of_case position (taken, bound_names, nested) =
    { clause; tag_of_case; position; bound_names; nested; taken; scope = new_scope (); parts = [] }
  in
  match clause with
  | Tag (_, _, p) -> start None p (Tbl.create 4, [| { bname = ""; inside = 0; at = 0; kind = Text; interval = (0L, 0L); steps = 0 } |], [||])
  | Case (b, _, p) -> (
      match own b.btag with
      | None -> invalid b.bpos ("the type has no case " ^ quote b.btag ^ " of its own")
      | Some c -> start (Some b.btag) p (fit_binder b c))

(* Step 2 for a clause. *)
let scope_clause ctx x =
  let is subject pat otherwise pos =
    let sum, captures, too_long = sum_pattern ctx x.taken pat in
    check_text pos otherwise;
    add_captures x.scope captures;
    Is_part { subject; pat; sum; captures; otherwise; pos; too_long }
  in
  x.parts <-
    (match x.clause with
    | Tag (pat, otherwise, p) ->
        x.scope.size <- 1;
        [ is 0 pat otherwise p ]
    | Case (_, conds, _) ->
        Array.iter (fun n -> add_variable x.scope n.bname n.kind ~capture:false ~absent:false) x.bound_names;
        List.map
          (fun (c : cond) ->
            match c.c with
            | CExpr e -> Expr_part (load_condition ctx x.scope c e)
            | CIs (s, pat) -> (
                match Tbl.find_opt x.scope.by_name s with
                | Some { kind = Text; capture = false; place; _ } -> is place pat c.otherwise c.cpos
                | _ -> invalid c.cpos ("is stands on a binder name of a String, not " ^ quote s)))
          conds)

(* A condition compiled: the values made for it are those from [from] to
   [upto], exclusive. *)
type compiled_condition = { from : int; upto : int; result : value; message : string option }

type compiled_part =
  | Compiled_is of {
      layout : tag Auto.layout;
      captures : value option array;  (** by tag, a capture as an operand *)
      conditions : compiled_condition list array;  (** by tag, those of a named pattern *)
    }
  | Compiled_expr of compiled_condition

(* A clause of the type [name], for a message. *)
let shown name x =
  match x.tag_of_case with None -> "the tag clause of " ^ quote name | Some tag -> "the clause of " ^ quote tag

(* Step 3 for a clause of the type [name]: what it costs is paid, and its conditions compiled,
   those of the named patterns it uses once for each use, with operands of
   their own. Gives the operations it takes for a value. *)
let size_clause ctx name x =
  let limit = if x.tag_of_case = None then max_tag_operations else max_case_operations in
  let b = builder ctx in
  let variables = Array.make (max 1 x.scope.size) None in
  let variable i = Option.get variables.(i) in
  Array.iteri (fun i (n : bound) -> variables.(i) <- Some (argument b ~owner:i ~interval:n.interval n.kind)) x.bound_names;
  let operations = ref (Array.length x.nested) in
  let next = ref (Array.length x.bound_names) in
  let condition c variable =
    let from = b.count in
    let result = compile b c.expr variable in
    { from; upto = b.count; result; message = c.otherwise }
  in
  let part = function
    | Expr_part c ->
        check_length c.pos c.otherwise;
        Load_cost.pay ctx.cost c.pos c.expr.size;
        operations := !operations + List.length c.expr.floats;
        List.iter (fun (v : variable) -> (variable v.place).used <- true) c.expr.floats;
        Compiled_expr (condition c variable)
    | Is_part { subject; pat; sum; captures; otherwise; pos; too_long } ->
        Option.iter (fun p -> too_large p (Printf.sprintf "an integer capture of more than %d digits" max_digits)) too_long;
        check_length pos otherwise;
        operations := !operations +! 1 +! sum.operations;
        if !operations > limit then
          too_large x.position (Printf.sprintf "%s takes more than %d operations for one value (rules.md §7.4)" (shown name x) limit);
        let own_node = if x.tag_of_case = None then 0 else 1 in
        Load_cost.pay ctx.cost pat.ppos (sum.nodes +! sum.entries +! own_node) ~pairs:(pairs sum);
        work_out_ranges ctx captures;
        (variable subject).used <- true;
        let layout = Auto.lay_out ~step:(Load_cost.step ctx.cost) (expansion ctx captures pat) in
        (* the captures as operands: the clause's own, and those of each use *)
        let of_use = Tbl.create 4 in
        let values =
          Array.map
            (function
              | Capture c, owner ->
                  let v = capture_value b ~owner:subject c in
                  Option.iter (fun use -> Tbl.replace of_use (use, c.place) v) owner;
                  Some v
              | Named _, _ -> None)
            layout.tag_of
        in
        List.iter (fun c -> variables.(!next + c.place) <- Tbl.find_opt of_use (-1, c.place)) captures;
        next := !next + List.length captures;
        let calls = b.calls in
        b.paid <- true;
        let conditions =
          Array.mapi
            (fun use -> function
              | Named p, _ ->
                  b.calls <- Keys.empty;
                  List.map (fun c -> condition c (fun i -> Option.get (Tbl.find_opt of_use (use, i)))) p.conditions
              | Capture _, _ -> [])
            layout.tag_of
        in
        b.calls <- calls;
        b.paid <- false;
        Compiled_is { layout; captures = values; conditions }
  in
  let parts = List.map part x.parts in
  let results =
    List.concat_map
      (function Compiled_expr c -> [ c.result ] | Compiled_is i -> List.concat_map (List.map (fun c -> c.result)) (Array.to_list i.conditions))
      parts
  in
  Load_cost.step ctx.cost (4 * b.count);  (* here, for the steps, and for the slots *)
  need b results;
  let operations = !operations +! count_operations b in
  if operations > limit then
    too_large x.position
      (Printf.sprintf "%s takes %d operations for one value, at most %d (rules.md §7.4)" (shown name x) operations limit);
  (b, variables, parts, operations)

(* ── the compiled clause ── *)

module E = Rule_eval

type 'a constants = { mutable items : 'a list;  (** the last first *) mutable count : int }

(* The operand of one more constant: the i-th is [-1 - i]. *)
let keep c x =
  c.items <- x :: c.items;
  c.count <- c.count + 1;
  -c.count

(* The slots and constants of a clause, counted out while it is made. *)
type pool = { mutable ints : int; mutable texts : int; mutable decimals : int; mutable floats : int;
              const_ints : int64 constants; const_texts : E.text constants; const_decimals : E.decimal constants; const_floats : float constants }

let domain_of (kind : kind) : E.domain =
  match kind with Text -> Texts | Only_compared (Float32 | Float64) -> Floats | Only_compared _ -> Decimals | _ -> Ints

let new_slot pool (d : E.domain) =
  match d with
  | Ints -> pool.ints <- pool.ints + 1; pool.ints - 1
  | Texts -> pool.texts <- pool.texts + 1; pool.texts - 1
  | Decimals -> pool.decimals <- pool.decimals + 1; pool.decimals - 1
  | Floats -> pool.floats <- pool.floats + 1; pool.floats - 1

let float_of (d : E.decimal) = float_of_string (Printf.sprintf "%s0.%se%d" (if d.neg then "-" else "") (if d.digits = "" then "0" else d.digits) d.point)

let constant pool (d : E.domain) (l : literal) =
  match (d, l.content) with
  | Texts, Text_literal (s, chars) -> keep pool.const_texts { s; chars; literal = l.id }
  | Decimals, Number_literal (n, _) -> keep pool.const_decimals n
  | Floats, Number_literal (n, _) -> keep pool.const_floats (float_of n +. 0.)
  | _ -> assert false

let operand pool (d : E.domain) (v : value) =
  match (v.known, v.from) with
  | Some n, _ when d = Ints -> keep pool.const_ints n
  | _, Of_literal l -> constant pool d l
  | _ -> v.slot

let lookup_set (d : E.domain) (s : set) : E.set =
  let numbers f = List.filter_map (fun (l, _) -> match l.content with Number_literal (n, w) -> f n w | Text_literal _ -> None) s.elements in
  let sorted compare l = Array.of_list (List.sort_uniq compare l) in
  match d with
  | Ints -> { E.empty_set with ints = sorted Int64.compare (numbers (fun _ w -> w)) }
  | Decimals -> { E.empty_set with decimals = sorted E.compare_decimal (numbers (fun n _ -> Some n)) }
  | Floats -> { E.empty_set with floats = sorted Float.compare (numbers (fun n _ -> Some (float_of n +. 0.))) }
  | Texts ->
      let texts = List.filter_map (fun (l, _) -> match l.content with Text_literal (t, _) -> Some t | Number_literal _ -> None) s.elements in
      { E.empty_set with texts = E.Strings.of_list texts; literals = sorted Int.compare (List.map (fun (l, _) -> l.id) s.elements) }

let instruction pool (v : value) : E.instr option =
  match v.from with
  | Operation { op; a; b; c; set } when v.used && v.known = None ->
      let kinds = List.map (fun x -> x.vkind) (operands op a b c) in
      let domain =
        match (op, List.find_opt (function Only_compared _ | Text -> true | _ -> false) kinds) with
        | If, _ -> E.Ints
        | _, Some (Only_compared _ as k) -> domain_of k
        | _, Some Text when List.for_all (fun k -> k = Text) kinds -> Texts
        | _ -> Ints
      in
      let o = operand pool domain in
      let a', b', c' =
        match op with
        | Has -> (a.present, 0, 0)
        | Default -> (o a, o b, a.present)
        | Neg | Not | Len | In -> (o a, 0, 0)
        | If | Range -> (o a, o b, o c)
        | _ -> (o a, o b, 0)
      in
      (* an operand that isn't there is read as slot 0, or a constant if there is none *)
      Some { op; dom = domain; a = a'; b = b'; c = c'; dst = v.slot; set = (match set with Some s -> lookup_set domain s | None -> E.empty_set) }
  | _ -> None

(* An end of a capture's range as an [int], of 63 bits: what the at most 18
   digits of a capture spell lies on the same side of it. *)
let narrow n = Int64.to_int (Int64.max (Int64.of_int min_int) (Int64.min (Int64.of_int max_int) n))

let kind_read (kind : kind) : E.kind =
  match kind with
  | Text -> Text
  | Bytes -> Byte_string
  | Collection -> Collection
  | Only_compared (Float32 | Float64) -> Float
  | Only_compared _ -> Number
  | _ -> Int64

let compile_clause x b variables parts operations (matchers : tag Auto.auto list) : tag E.clause =
  let none () = { items = []; count = 0 } in
  let pool =
    { ints = 1; texts = 0; decimals = 0; floats = 0; const_ints = none (); const_texts = none (); const_decimals = none (); const_floats = none () }
  in
  let values = Array.of_list (List.rev b.values) in
  Array.iter
    (fun v ->
      if v.asked && v.from = Captured then v.present <- new_slot pool Ints;
      match v.from with
      | Of_literal _ -> ()
      | _ -> if v.used && v.known = None then v.slot <- new_slot pool (domain_of v.vkind))
    values;
  (* the arguments that something reads, in their order *)
  let inside = Array.make (Array.length x.nested + 1) [] in
  Array.iteri
    (fun i (n : bound) ->
      let v = Option.get variables.(i) in
      if v.used then inside.(n.inside) <- (n.at, E.Value (kind_read n.kind, v.slot, n.steps)) :: inside.(n.inside))
    x.bound_names;
  let binds i =
    let sorted = List.sort (fun (a, _) (b, _) -> Int.compare a b) inside.(i) in
    List.rev (fst (List.fold_left (fun (acc, before) (at, read) -> ({ E.skip = at - before; read } :: acc, at)) ([], 0) sorted))
  in
  for i = Array.length x.nested downto 1 do
    let n = x.nested.(i - 1) in
    if inside.(i) <> [] then inside.(n.inside) <- (n.at, E.Nested (binds i)) :: inside.(n.inside)
  done;
  let code = ref [] and count = ref 0 in
  let condition ?(nans = []) c : E.condition =
    let from = !count in
    for i = c.from to c.upto - 1 do
      Option.iter (fun i -> code := i :: !code; incr count) (instruction pool values.(i))
    done;
    { from; upto = !count; result = operand pool Ints c.result; nans; otherwise = c.message }
  in
  let bounds = length_bounds (match x.clause with Case (_, conds, _) -> conds | Tag _ -> []) in
  let step matchers part compiled =
    match (part, compiled) with
    | Expr_part c, Compiled_expr k ->
        let nans = List.map (fun (v : variable) -> (Option.get variables.(v.place)).slot) c.expr.floats in
        (matchers, E.Condition (condition ~nans k))
    | Is_part { subject; pat; sum; otherwise; _ }, Compiled_is { layout; captures; conditions } ->
        let wanted = ref Auto.no_events and texts = ref [] and after = ref [] in
        Array.iteri
          (fun tag (what, _) ->
            let want ~open_ =
              let own = Auto.Tags.one tag in
              wanted := Auto.both !wanted { closed = own; opened = (if open_ then own else Auto.Tags.none) }
            in
            match (what, captures.(tag)) with
            | Capture { integer = Some _; range = lo, hi; _ }, Some v ->
                want ~open_:true;
                after := E.In_range { tag; lo = narrow lo; hi = narrow hi; slot = v.slot; present = v.present } :: !after
            | Capture _, Some v ->
                if v.used || v.asked then begin
                  want ~open_:v.used;
                  texts := { E.tag; slot = v.slot; present = v.present } :: !texts
                end
            | _ ->
                want ~open_:false;
                after := E.Holds { tag; conditions = List.map condition conditions.(tag) } :: !after)
          layout.tag_of;
        let auto, rest = match matchers with m :: rest -> (m, rest) | [] -> assert false in
        let cost = (Load_cost.per_entry *! sum.nodes) +! pairs sum in
        let matcher = Auto.matcher auto ~wanted:!wanted ~cost in
        let bound = if x.tag_of_case = None then None else bound_of pat sum bounds in
        ( rest,
          E.Is { text = (Option.get variables.(subject)).slot; matcher; bound; texts = List.rev !texts; after = List.rev !after; message = otherwise } )
    | _ -> assert false
  in
  let _, steps = List.fold_left2 (fun (matchers, acc) p c -> let m, s = step matchers p c in (m, s :: acc)) (matchers, []) x.parts parts in
  let const_ints = Bytes.create (8 * pool.const_ints.count) in
  List.iteri (fun i n -> Bytes.set_int64_ne const_ints (8 * i) n) (List.rev pool.const_ints.items);
  let constants c = Array.of_list (List.rev c.items) in
  {
    binds = binds 0;
    steps = List.rev steps;
    code = Array.of_list (List.rev !code);
    ints = pool.ints;
    texts = pool.texts;
    decimals = pool.decimals;
    floats = pool.floats;
    const_ints;
    const_texts = constants pool.const_texts;
    const_decimals = constants pool.const_decimals;
    const_floats = constants pool.const_floats;
    operations;
    tag_steps = (match x.clause with Tag _ -> x.bound_names.(0).steps | Case _ -> 0);
  }

(* ── a type's rule ── *)

(* What the rule of a type costs to check. *)
type type_cost = { of_def : Types.def; clauses : clause_cost list }

let load_type ctx (a : Schema_ast.def) (d : Types.def) (r : rule) : tag E.rule * type_cost =
  (* 1. place *)
  let direct = (match a.body with Schema_ast.Variant _ -> true | _ -> false) && not a.paren in
  if not direct then invalid r.bypos "a rule stands only on a variant written directly as the type";
  if a.params <> [] then invalid r.bypos "a rule on a type with parameters";
  if r.clauses = [] then invalid r.bypos "by without a clause";
  if not (List.exists (fun x -> x.ok) r.examples) then invalid r.bypos "a rule without an ok example";
  if not (List.exists (fun x -> not x.ok) r.examples) then invalid r.bypos "a rule without a bad example";
  let own = Tbl.create 8 in
  (match (a.body, d.own) with
  | Variant v, Some { body = { shape = Variant types; _ }; _ } ->
      List.iter (function Schema_ast.Case c -> Option.iter (Tbl.replace own c.tag) (Types.case types c.tag) | VSpread _ -> ()) v.alts
  | _ -> ());
  let seen = Tbl.create 8 in
  let clauses =
    List.map
      (fun c ->
        let key, p = match c with Tag (_, _, p) -> ("", p) | Case (b, _, _) -> (b.btag, b.bpos) in
        if Tbl.mem seen key then invalid p (if key = "" then "two tag clauses" else "two clauses for the case " ^ quote key);
        Tbl.replace seen key ();
        place_clause (Tbl.find_opt own) c)
      r.clauses
  in
  (* a tag clause rejects every value with a payload (§4.3) *)
  if Tbl.mem seen "" then
    List.iter
      (function
        | Case ({ subs = Some (_ :: _); btag; bpos }, _, _) ->
            invalid bpos ("the clause for " ^ quote btag ^ " is never reached: beside a tag clause, every value with a payload is rejected")
        | _ -> ())
      r.clauses;
  (* 2. scope and kinds *)
  check_text r.bypos (Some r.by);
  List.iter (scope_clause ctx) clauses;
  (* 3. size *)
  check_length r.bypos (Some r.by);
  let sized = List.map (fun x -> (x, size_clause ctx a.name x)) clauses in
  (* 4. intervals *)
  check_later ctx;
  (* 5. patterns, of every clause *)
  let automata =
    List.map
      (fun (x, (_, _, parts, _)) ->
        List.concat_map Fun.id
          (List.map2
             (fun part compiled ->
               match (part, compiled) with
               | Is_part { pat; sum; subject; _ }, Compiled_is { layout; _ } ->
                   let auto, width = automaton ctx pat.ppos layout in
                   if x.tag_of_case = None && not (Auto.only_tags auto) then
                     invalid pat.ppos "a tag clause's pattern accepts more than tags, [A-Z][A-Za-z0-9_]*";
                   [ (auto, { counted = sum; width }, subject) ]
               | _ -> [])
             x.parts parts))
      sized
  in
  (* 6. the steps for each character, of every clause *)
  List.iter2
    (fun (x, (b, _, _, _)) uses ->
      let add owner steps = x.bound_names.(owner).steps <- x.bound_names.(owner).steps +! steps in
      List.iter (fun (_, u, subject) -> add subject (2 * u.width)) uses;
      count_steps b add;
      Array.iter
        (fun (n : bound) ->
          if n.steps > max_steps then
            too_large x.position
              (Printf.sprintf "%s takes %d steps for each character of %s, at most %d (rules.md §7.5)" (shown a.name x) n.steps
                 (if x.tag_of_case = None then "the tag" else "an argument")
                 max_steps))
        x.bound_names)
    sized automata;
  (* 7. examples *)
  List.iter
    (fun (x : example) ->
      Load_cost.step ctx.cost 1;  (* decoding it has a meter of its own *)
      if Result.is_error (Decode.decode_value ~rules:false d x.value) then
        invalid x.xpos "an example that is not a value of the type's shape")
    r.examples;
  let compiled =
    List.map2
      (fun (x, (b, variables, parts, operations)) uses ->
        (x.tag_of_case, compile_clause x b variables parts operations (List.map (fun (a, _, _) -> a) uses)))
      sized automata
  in
  let cases = List.filter_map (function Some tag, c -> Some (tag, E.case_of c) | None, _ -> None) compiled in
  ( { tag_clause = List.assoc_opt None compiled; cases = E.Cases.of_list cases },
    {
      of_def = d;
      clauses =
        List.map2
          (fun (x, (_, _, _, operations)) uses ->
            {
              tag = x.tag_of_case;
              cpos = x.position;
              operations;
              names = x.bound_names;
              nests = x.nested;
              clause_uses = List.map (fun (_, u, _) -> u) uses;
            })
          sized automata;
    } )

(* ── a file ── *)

type file_rules = {
  types : type_cost list;
  patterns : (string * use) list;  (** the named patterns *)
  compiled : (string * tag E.rule) list;  (** by type name *)
}

let no_rules = { types = []; patterns = []; compiled = [] }

(* Loads the rules of a file: [types] are its types in source order, each
   with its checked definition, on which its rule is set; [entries] are those
   of each definition of the schema, paid for already. [place] is checked
   first for each type (test-suite/rules/formats.md, Appendix A). *)
let load ~cost ~entries ?(place = fun _ -> ()) (types : (Schema_ast.def * Types.def) list) (tops : top list) : file_rules =
  if tops = [] && List.for_all (fun ((d : Schema_ast.def), _) -> d.rule = None) types then begin
    List.iter (fun (a, _) -> place a) types;
    no_rules
  end
  else begin
    let ctx = { defs = Tbl.create 16; literals = new_literals (); cost; functions = []; uses = []; later = None } in
    let costs = ref [] and compiled = ref [] in
    let load_def ((a : Schema_ast.def), (d : Types.def)) =
      place a;
      Option.iter
        (fun r ->
          Load_cost.enter ctx.cost a.name ~of_type:d.number ~before:(Load_cost.per_entry *! entries.(d.number));
          let rule, cost = load_type ctx a d r in
          d.rule <- Some (E.check rule);
          compiled := (a.name, rule) :: !compiled;
          costs := cost :: !costs)
        a.rule
    in
    let load_top = function
      | Chars (c, i) -> (i, c.cdpos, fun () -> load_chars ctx c)
      | Fn (f, i) -> (i, f.fpos, fun () -> load_fn ctx f)
      | Rule_ast.Pattern (p, i) -> (i, p.pdpos, fun () -> load_pattern ctx p)
    in
    List.map (fun ((a : Schema_ast.def), d) -> (a.seq, a.typos, fun () -> load_def (a, d))) types @ List.map load_top tops
    |> List.sort (fun (a, _, _) (b, _, _) -> Int.compare a b)
    |> List.iter (fun (_, pos, go) -> Load_cost.placed cost pos go);
    List.iter (fun ((f : fn), p) -> if not f.called then invalid p ("the function " ^ f.fname ^ " is never called")) (List.rev ctx.functions);
    { types = List.rev !costs; patterns = List.rev ctx.uses; compiled = List.rev !compiled }
  end

(* ── several clauses on one argument (§7.5, "Every reader counts") ── *)

(* What stands at a place of a clause's binder: a nested binder, by its
   number, or a name with the clause's own steps. *)
type at_place = Binder of int | Name of int

let places (c : clause_cost) =
  let t = Tbl.create 8 in
  Array.iteri (fun i (n : nest) -> Tbl.replace t (n.inside, n.at) (Binder (i + 1))) c.nests;
  Array.iter (fun (n : bound) -> Tbl.replace t (n.inside, n.at) (Name n.steps)) c.names;
  t

(* Adds to the steps of each argument those of the clauses of the types
   inside that read it too; raises [too_large] at the clause that brings a
   sum above the limit. [files] are the files' types with rules, in order. *)
let sum_steps cost (files : (type_cost list * ((unit -> unit) -> unit)) list) =
  let clauses = Tbl.create 16 in
  List.iter
    (fun (types, _) ->
      List.iter
        (fun t ->
          List.iter
            (fun c -> if c.tag <> None then Tbl.replace clauses (t.of_def.number, Option.get c.tag) (lazy (places c)))
            t.clauses)
        types)
    files;
  let add c =
    (* by nested binder, the clauses inside that reach it, each with its
       own binder at that place: one more at each level, at most 128 *)
    let readers = Array.make (Array.length c.nests + 1) [] in
    Array.iteri
      (fun i (n : nest) ->
        Load_cost.step cost (1 + List.length readers.(n.inside));
        let further =
          List.filter_map
            (fun (at, inner) -> match Tbl.find_opt (Lazy.force at) (inner, n.at) with Some (Binder j) -> Some (at, j) | _ -> None)
            readers.(n.inside)
        in
        let own =
          match n.of_type.own with
          | Some { body = { shape = Variant { cases = [| k |]; _ }; _ }; _ } -> Tbl.find_opt clauses (n.of_type.number, k.tag.text)
          | _ -> None
        in
        readers.(i + 1) <- (match own with Some at -> (at, 0) :: further | None -> further))
      c.nests;
    Array.map
      (fun (n : bound) ->
        (* an argument that this clause doesn't read is the other clauses' *)
        Load_cost.step cost (1 + List.length readers.(n.inside));
        if n.steps = 0 then 0
        else
          List.fold_left
            (fun sum (at, inner) -> match Tbl.find_opt (Lazy.force at) (inner, n.at) with Some (Name s) -> sum +! s | _ -> sum)
            n.steps readers.(n.inside))
      c.names
  in
  List.map
    (fun (types, in_file) ->
      List.map
        (fun t ->
          List.map
            (fun c ->
              let sums =
                if Array.length c.nests = 0 then Array.map (fun (n : bound) -> n.steps) c.names
                else begin
                  let sums = ref [||] in
                  in_file (fun () -> Load_cost.placed cost c.cpos (fun () -> sums := add c));
                  !sums
                end
              in
              Array.iter
                (fun sum ->
                  if sum > max_steps then
                    in_file (fun () ->
                        too_large c.cpos
                          (Printf.sprintf "the clause of %s and those of the types inside take %d steps for each character of an argument, at most %d (rules.md §7.5)"
                             (quote (Option.value c.tag ~default:""))
                             sum max_steps)))
                sums;
              (c, sums))
            t.clauses)
        types)
    files
