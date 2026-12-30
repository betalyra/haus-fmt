(* Expressions of the rule language on their way to a program (rules.md §6,
   §7.2): flattened to lists of nodes where they are written, checked for
   kinds, then compiled to operations, equal ones once. A call is followed
   with a list of the calls that wait for it, never on the call stack: a
   chain of functions may have any length that the load cost allows. *)

open Rule_ast
module E = Rule_eval
module Tbl = Ptbl

let invalid (l, c) msg = Error.raise_at "rule-invalid" l c msg
let too_large (l, c) msg = Error.raise_at "rule-too-large" l c msg
let quote = Error.quote

(* ── literals ── *)

(* A literal of the file, once for all that are equal (§7.2). *)
type literal = { id : int; content : content }

and content =
  | Text_literal of string * int  (** and how many characters it has *)
  | Number_literal of E.decimal * int64 option  (** and its integer, if it is one within 64 bits *)

type literals = {
  texts : (string, literal) Tbl.t;
  numbers : (E.decimal, literal) Tbl.t;
  sets : (int list, int) Tbl.t;  (** the sets, by the literals in them *)
  mutable count : int;
}

let new_literals () = { texts = Tbl.create 16; numbers = Tbl.create 16; sets = Tbl.create 4; count = 0 }

let intern t table key content =
  match Tbl.find_opt table key with
  | Some l -> l
  | None ->
      let l = { id = t.count; content = content () } in
      t.count <- t.count + 1;
      Tbl.replace table key l;
      l

let text_literal t s = intern t t.texts s (fun () -> Text_literal (s, Utf8.length s))

let number_literal t ~neg (l : lit) =
  let d = E.decimal_of ((if neg then "-" else "") ^ l.digits ^ match l.fraction with Some f -> "." ^ f | None -> "") in
  intern t t.numbers d (fun () ->
      let whole =
        let n = String.length d.digits in
        if n = 0 then Some 0L
        else if d.point < n || d.point > 19 then None
        else Int64.of_string_opt ((if d.neg then "-" else "") ^ d.digits ^ String.make (d.point - n) '0')
      in
      Number_literal (d, whole))

(* The integer of a literal used in arithmetic: its digits themselves must
   fit 64 bits, before a minus (§6.5). *)
let integer l =
  match l.content with Number_literal (_, Some v) when not (Int64.equal v Int64.min_int) -> Some v | _ -> None

let set_number t (elements : literal list) =
  let key = List.map (fun l -> l.id) elements in
  match Tbl.find_opt t.sets key with
  | Some n -> n
  | None ->
      let n = Tbl.length t.sets in
      Tbl.replace t.sets key n;
      n

(* ── kinds (§6.1) ── *)

type compared = Any_int | Uint64 | Decimal | Float32 | Float64
type kind = Integer | Only_compared of compared | Text | Bytes | Collection | Fraction | Condition

let is_float = function Only_compared (Float32 | Float64) -> true | _ -> false

(* Whether a literal may be compared with a number of the kind (§6.6). *)
let takes c l ~fraction =
  let within limit =
    match l.content with
    | Number_literal (_, Some v) -> Int64.compare (Int64.neg limit) v <= 0 && Int64.compare v limit <= 0
    | _ -> false
  in
  match c with
  | Decimal -> true
  | Any_int | Uint64 -> not fraction
  | Float64 -> (not fraction) && within 9007199254740992L
  | Float32 -> (not fraction) && within 16777216L

(* ── expressions as lists ── *)

(* What a name of a scope stands for: an argument or a capture. *)
type variable = { place : int; kind : kind; capture : bool; absent : bool }

type set = { number : int; elements : (literal * bool) list;  (** and whether it has a fraction *) lookup : int  (** its operations (§7.4) *) }

(* A node's parts are nodes before it, by their places. *)
type node = { what : what; pos : pos }

and what =
  | Literal of literal * bool  (** written with a fraction *)
  | Parameter of int
  | Variable of variable
  | Group of int  (** parentheses around a literal, which is none any more (§6.2) *)
  | Unary of E.op * int
  | Binary of E.op * int * int
  | Ternary of E.op * int * int * int
  | In_set of int * set
  | Has of variable
  | Default of variable * literal * bool
  | Call of fn * int list

and flat = { nodes : node array; size : int;  (** its nodes as §7.2 counts them *) floats : variable list  (** the float arguments it names, each once *) }

and fn = {
  fname : string;
  number : int;
  arity : int;
  body : flat;
  mutable kinds : (kind list * kind) option;  (** its parameters' and its body's, fixed at its first call (§6.4) *)
  mutable called : bool;
}

(* What the names in an expression are looked up in. *)
type names = { literals : literals; variable : string -> variable option; parameter : string -> int option; fn : string -> fn option }

let op_of_cmp = function Eq -> E.Eq | Ne -> E.Ne | Le -> E.Le | Ge -> E.Ge | Lt -> E.Lt | Gt -> E.Gt
let op_of_arith = function Add -> E.Add | Sub -> E.Sub | Mul -> E.Mul | Div -> E.Div | Mod -> E.Mod
let is_literal (e : expr) = match e.e with ENum _ | ENeg { e = ENum _; _ } -> true | _ -> false

(* ⌈log₂ k⌉ + 1. *)
let lookup_operations k =
  let rec go n size = if size >= k then n else go (n + 1) (2 * size) in
  go 1 1

(* Flattens an expression: its scope is checked here. It recurses as deep as
   the expression is nested, at most 128 levels (§7.6). *)
let flatten (names : names) (e : expr) : flat =
  let nodes = ref [] and count = ref 0 and size = ref 0 and floats = Tbl.create 0 in
  let add ?(weight = 1) pos what =
    nodes := { what; pos } :: !nodes;
    incr count;
    size := !size + weight;
    !count - 1
  in
  let number ~neg l = (number_literal names.literals ~neg l, l.fraction <> None) in
  let setlit = function LNum (neg, l) -> number ~neg l | LStr s -> (text_literal names.literals s, false) in
  let capture pos n =
    match names.variable n with Some v when v.capture -> v | _ -> invalid pos (quote n ^ " is no capture: has and ?? take one")
  in
  let rec go (e : expr) =
    let p = e.epos in
    let chain op l = match List.map go l with first :: rest -> List.fold_left (fun a b -> add p (Binary (op, a, b))) first rest | [] -> assert false in
    match e.e with
    | ENum l -> let l, f = number ~neg:false l in add p (Literal (l, f))
    | ENeg { e = ENum l; _ } -> let l, f = number ~neg:true l in add p (Literal (l, f))
    | EStr s -> add p (Literal (text_literal names.literals s, false))
    | EName n -> (
        match (names.parameter n, names.variable n) with
        | Some i, _ -> add p (Parameter i)
        | None, None -> invalid p (quote n ^ " is not defined here")
        | None, Some v ->
            if v.absent then invalid p ("the capture " ^ n ^ " may be absent: use has(" ^ n ^ ") or " ^ n ^ " ?? a default");
            if is_float v.kind then Tbl.replace floats v.place v;
            add p (Variable v))
    | EParen x when is_literal x -> let i = go x in add ~weight:0 p (Group i)
    | EParen x -> go x
    | ENeg x -> let i = go x in add p (Unary (Neg, i))
    | ENot x -> let i = go x in add p (Unary (Not, i))
    | EIf (a, b, c) -> ternary p E.If a b c
    | ERange (a, b, c) -> ternary p E.Range a b c
    | EOr l -> chain E.Or l
    | EAnd l -> chain E.And l
    | ECmp (op, a, b) -> let a = go a in let b = go b in add p (Binary (op_of_cmp op, a, b))
    | ESet (a, items) ->
        let a = go a in
        let elements = List.map setlit items in
        let k = List.length elements in
        add ~weight:(1 + k) p (In_set (a, { number = set_number names.literals (List.map fst elements); elements; lookup = lookup_operations k }))
    | EChain (first, ops) ->
        let left = go first in
        fst
          (List.fold_left
             (fun (a, literal) (op, (x : expr)) ->
               (match (op, x.e) with
               | Mul, _ when not (literal || is_literal x) -> invalid x.epos "* takes a number literal on one side"
               | (Div | Mod), ENum { digits; fraction = None } when digits <> "0" -> ()
               | (Div | Mod), _ -> invalid x.epos "div and mod take a positive number literal"
               | _ -> ());
               let b = go x in
               (add p (Binary (op_of_arith op, a, b)), false))
             (left, is_literal first) ops)
    | ELen [ x ] -> let i = go x in add p (Unary (Len, i))
    | ELen _ -> invalid p "len takes one argument"
    | EHas [ { e = EName n; _ } ] -> add p (Has (capture p n))
    | EHas _ -> invalid p "has takes one capture"
    | EDefault (n, d) ->
        let v = capture p n in
        let l, fraction = setlit d in
        add p (Default (v, l, fraction))
    | ECall (f, args) -> (
        match names.fn f with
        | None -> invalid p (quote f ^ " is no function defined before")
        | Some fn ->
            if List.length args <> fn.arity then invalid p (Printf.sprintf "%s takes %d arguments" f fn.arity);
            fn.called <- true;
            let args = List.map go args in
            add p (Call (fn, args)))
  and ternary p op a b c =
    let a = go a in
    let b = go b in
    let c = go c in
    add p (Ternary (op, a, b, c))
  in
  ignore (go e);
  { nodes = Array.of_list (List.rev !nodes); size = !size; floats = Tbl.fold (fun _ v l -> v :: l) floats [] }

(* ── the kinds of an expression ── *)

let literal_kind l fraction = match l.content with Text_literal _ -> Text | Number_literal _ -> if fraction then Fraction else Integer

(* The kind of one node, those before it known. *)
let kind_at (f : flat) (own : kind array) (params : kind array) (n : node) : kind =
  let wrong why = invalid n.pos why in
  let need i want = if own.(i) <> want then wrong "an operand of another kind" in
  let literal i = match f.nodes.(i).what with Literal (l, fraction) -> Some (l, fraction) | _ -> None in
  let compared c i =
    match literal i with
    | Some (l, fraction) when own.(i) <> Text ->
        if not (takes c l ~fraction) then wrong "a literal that a number of this type can't be compared with (rules.md §6.6)"
    | _ -> wrong "a number that is only compared is compared with one of its type, or a literal written there"
  in
  match n.what with
  | Literal (l, fraction) -> literal_kind l fraction
  | Parameter i -> params.(i)
  | Variable v -> v.kind
  | Group i -> own.(i)
  | Unary (Neg, a) -> need a Integer; Integer
  | Unary (Not, a) -> need a Condition; Condition
  | Unary (_, a) -> ( match own.(a) with Text | Bytes | Collection -> Integer | _ -> wrong "len takes a text, bytes, an array or a map")
  | Binary ((Add | Sub | Mul | Div | Mod), a, b) -> need a Integer; need b Integer; Integer
  | Binary ((And | Or), a, b) -> need a Condition; need b Condition; Condition
  | Binary (op, a, b) ->
      (match (own.(a), own.(b)) with
      | Integer, Integer -> ()
      | Text, Text when op = Eq || op = Ne -> ()
      | Only_compared c, Only_compared d when c = d -> ()
      | Only_compared c, _ -> compared c b
      | _, Only_compared c -> compared c a
      | _ -> wrong "operands of kinds that aren't compared");
      Condition
  | Ternary (If, c, a, b) ->
      need c Condition;
      if own.(a) <> own.(b) || not (own.(a) = Integer || own.(a) = Condition) then wrong "if takes two integers or two conditions";
      own.(a)
  | Ternary (_, a, lo, hi) ->
      (match own.(a) with
      | Integer -> need lo Integer; need hi Integer
      | Only_compared c -> compared c lo; compared c hi
      | _ -> wrong "in .. takes a number");
      Condition
  | In_set (a, s) ->
      List.iter
        (fun (l, fraction) ->
          let ok =
            match (own.(a), literal_kind l fraction) with
            | Integer, Integer | Text, Text -> true
            | Only_compared c, (Integer | Fraction) -> takes c l ~fraction
            | _ -> false
          in
          if not ok then wrong "a set holds literals of the kind that is looked up")
        s.elements;
      Condition
  | Has _ -> Condition
  | Default (v, l, fraction) -> if literal_kind l fraction <> v.kind then wrong "the default of ?? is a literal of the capture's kind"; v.kind
  | Call _ -> assert false

(* An expression whose kinds are being found, or a call's body. *)
type kind_frame = { flat : flat; own : kind array; params : kind array; of_fn : fn option; mutable next : int }

(* The kind of an expression. A function's body is looked at once, at its
   first call. *)
let kind_of cost (f : flat) : kind =
  Load_cost.step cost f.size;
  let frame flat params of_fn = { flat; own = Array.make (Array.length flat.nodes) Integer; params; of_fn; next = 0 } in
  let rec run x waiting =
    if x.next = Array.length x.flat.nodes then begin
      let result = x.own.(x.next - 1) in
      Option.iter (fun fn -> fn.kinds <- Some (Array.to_list x.params, result)) x.of_fn;
      match waiting with [] -> result | y :: rest -> run y rest
    end
    else begin
      let n = x.flat.nodes.(x.next) in
      let found k =
        x.own.(x.next) <- k;
        x.next <- x.next + 1;
        run x waiting
      in
      match n.what with
      | Call (fn, args) -> (
          let kinds = List.map (fun i -> x.own.(i)) args in
          if List.mem Fraction kinds then invalid n.pos "a fraction is only compared with a Decimal, where it is written";
          match fn.kinds with
          | Some (fixed, _) when fixed <> kinds -> invalid n.pos (fn.fname ^ " is called with other kinds than at its first call")
          | Some (_, result) -> found result
          | None ->
              Load_cost.step cost fn.body.size;
              run (frame fn.body (Array.of_list kinds) (Some fn)) (x :: waiting))
      | _ -> found (kind_at x.flat x.own x.params n)
    end
  in
  run (frame f [||] None) []

(* ── programs (§7.2) ── *)

(* An operand of a clause's operations: an argument, a capture, a literal, or
   the result of an operation. *)
type value = {
  n : int;
  from : from;
  vkind : kind;
  owner : int;  (** the argument whose characters it holds, or -1 *)
  interval : int64 * int64;  (** of an integer (§6.5) *)
  known : int64 option;  (** an integer or condition that literals decide *)
  mutable used : bool;  (** a condition's result needs it *)
  mutable asked : bool;  (** or, of a capture, whether it took part *)
  mutable slot : int;
  mutable present : int;
}

and from =
  | Argument
  | Captured
  | Of_literal of literal
  | Operation of { op : E.op; a : value; b : value; c : value; set : set option }

module Keys = Map.Make (struct
  type t = int list

  let compare = List.compare Int.compare
end)

(* The program of a clause, of a named pattern's conditions, or of an end of
   a capture's range. *)
type builder = {
  literals : literals;
  cost : Load_cost.t;
  later : string -> pos -> unit;  (** notes the first error of the step of intervals (§8.2) *)
  mutable values : value list;  (** the last first *)
  mutable count : int;
  mutable operations : value Keys.t;
  mutable calls : value Keys.t;  (** the distinct calls so far, and what they gave *)
  mutable paid : bool;  (** the calls are paid for already *)
}

let new_builder ~literals ~cost ~later =
  { literals; cost; later; values = []; count = 0; operations = Keys.empty; calls = Keys.empty; paid = false }

let new_value b ?(owner = -1) ?(interval = (0L, 0L)) ?known from vkind =
  let v = { n = b.count; from; vkind; owner; interval; known; used = false; asked = false; slot = -1; present = -1 } in
  b.count <- b.count + 1;
  b.values <- v :: b.values;
  v

let argument b ~owner ~interval kind = new_value b ~owner ~interval Argument kind
let captured b ~owner ~interval kind = new_value b ~owner ~interval Captured kind

let shared b key make =
  match Keys.find_opt key b.operations with
  | Some v -> v
  | None ->
      let v = make () in
      b.operations <- Keys.add key v b.operations;
      v

let of_literal b l =
  shared b [ -1; l.id ] (fun () ->
      match l.content with
      | Text_literal _ -> new_value b (Of_literal l) Text
      | Number_literal _ ->
          let v = Option.value (integer l) ~default:0L in
          new_value b ~interval:(v, v) ~known:v (Of_literal l) Integer)

(* ── intervals ── *)

exception Overflow

let ( +^ ) a b =
  let s = Int64.add a b in
  if Int64.compare a 0L >= 0 = (Int64.compare b 0L >= 0) && Int64.compare a 0L >= 0 <> (Int64.compare s 0L >= 0) then raise Overflow else s

let neg_exact a = if Int64.equal a Int64.min_int then raise Overflow else Int64.neg a
let sub_exact a b = if Int64.equal b Int64.min_int then if Int64.compare a 0L < 0 then Int64.sub a b else raise Overflow else a +^ Int64.neg b

let mul_exact a b =
  if Int64.equal a 0L || Int64.equal b 0L then 0L
  else
    let p = Int64.mul a b in
    if (Int64.equal a (-1L) && Int64.equal b Int64.min_int) || (Int64.equal b (-1L) && Int64.equal a Int64.min_int) then raise Overflow
    else if Int64.equal (Int64.div p b) a then p
    else raise Overflow

let low a b = if Int64.compare a b <= 0 then a else b
let high a b = if Int64.compare a b >= 0 then a else b

let interval_of (op : E.op) (a : value) (b : value) (c : value) =
  let lo, hi = a.interval and lo', hi' = b.interval in
  match op with
  | Neg -> (neg_exact hi, neg_exact lo)
  | Add -> (lo +^ lo', hi +^ hi')
  | Sub -> (sub_exact lo hi', sub_exact hi lo')
  | Mul ->
      (* one is a literal *)
      let x = mul_exact lo lo' and y = mul_exact hi hi' in
      (low x y, high x y)
  | Div -> (E.floor_div lo lo', E.floor_div hi lo')
  | Mod -> (0L, Int64.pred lo')
  | Len -> (0L, Int64.of_int E.max_len)
  | If when b.vkind = Integer -> (low lo' (fst c.interval), high hi' (snd c.interval))
  | Default when a.vkind = Integer -> (low lo lo', high hi hi')
  | _ -> (0L, 0L)

(* ── operations ── *)

let op_code (op : E.op) =
  match op with
  | Neg -> 0 | Add -> 1 | Sub -> 2 | Mul -> 3 | Div -> 4 | Mod -> 5 | Eq -> 6 | Ne -> 7 | Lt -> 8 | Le -> 9 | Gt -> 10
  | Ge -> 11 | Not -> 12 | And -> 13 | Or -> 14 | If -> 15 | Range -> 16 | Len -> 17 | Has -> 18 | Default -> 19 | In -> 20

(* The operands that count, of the three that every operation has. *)
let operands (op : E.op) a b c =
  match op with Neg | Not | Len | Has | In -> [ a ] | If | Range -> [ a; b; c ] | _ -> [ a; b ]

(* The result of an operation that literals decide. *)
let fold (op : E.op) (a : value) (b : value) (c : value) set =
  let of_bool x = Some (if x then 1L else 0L) in
  match (op, a.from, b.from) with
  | In, Of_literal l, _ -> of_bool (List.exists (fun (e, _) -> e.id = l.id) (Option.get set).elements)
  | In, _, _ when a.known <> None ->
      of_bool (List.exists (fun (e, _) -> match e.content with Number_literal (_, w) -> w <> None && w = a.known | _ -> false) (Option.get set).elements)
  | Len, Of_literal { content = Text_literal (_, n); _ }, _ -> Some (Int64.of_int n)
  | (Eq | Ne), Of_literal ({ content = Text_literal _; _ } as l), Of_literal ({ content = Text_literal _; _ } as m) -> of_bool (l.id = m.id = (op = Eq))
  | (In | Len | Has | Default), _, _ -> None
  | _ -> (
      match (a.known, b.known, c.known) with
      | Some x, Some y, Some z when a.vkind <> Text && b.vkind <> Text -> Some (E.int_op op x y z)
      | _ -> None)

(* The operation on the operands: the one there is, or a new one with its
   interval. *)
let operation b ?(set : set option) (op : E.op) ?y ?z pos (x : value) =
  let y = Option.value y ~default:x in
  let z = Option.value z ~default:x in
  let xs = operands op x y z in
  let key = op_code op :: (match set with Some s -> [ x.n; s.number ] | None -> List.map (fun v -> v.n) xs) in
  shared b key (fun () ->
      (* literals used as integers, not compared with a number that is only
         compared, fit 64 bits *)
      let compared = List.exists (fun v -> match v.vkind with Only_compared _ -> true | _ -> false) xs in
      let beyond v = match v.from with Of_literal ({ content = Number_literal _; _ } as l) -> integer l = None | _ -> false in
      (* of a set that an integer is looked up in; there -2^63 fits *)
      let beyond_set () =
        match set with
        | Some s when x.vkind = Integer -> List.exists (fun (l, _) -> match l.content with Number_literal (_, None) -> true | _ -> false) s.elements
        | _ -> false
      in
      let interval =
        if (not compared) && (List.exists beyond xs || beyond_set ()) then None else try Some (interval_of op x y z) with Overflow -> None
      in
      if interval = None then b.later "an integer that may not fit 64 bits" pos;
      let kind =
        match op with
        | Neg | Add | Sub | Mul | Div | Mod | Len -> Integer
        | If -> y.vkind
        | Default -> x.vkind
        | _ -> Condition
      in
      let owner = if op = Default then x.owner else -1 in
      let known = if compared || interval = None then None else fold op x y z set in
      new_value b ~owner ?interval ?known (Operation { op; a = x; b = y; c = z; set }) kind)

(* An integer literal that stands where an integer is used. *)
let check_integer b pos v = match v.from with Of_literal ({ content = Number_literal _; _ } as l) when integer l = None -> b.later "an integer beyond 64 bits" pos | _ -> ()

(* ── compiling an expression ── *)

type call_frame = { code : flat; results : value array; given : value array; key : int list; mutable at : int }

(* The value of an expression whose variables stand for [variables], by their
   places. Each distinct call is paid for before its body is compiled, and
   compiled once. An error in a body is placed at the call. *)
let compile b (f : flat) (variables : int -> value) : value =
  Load_cost.step b.cost f.size;
  match f.nodes with
  | [||] -> assert false
  | _ ->
      let some = match b.values with v :: _ -> v | [] -> of_literal b (text_literal b.literals "") in
      let frame code given key = { code; results = Array.make (Array.length code.nodes) some; given; key; at = 0 } in
      let first = frame f [||] [] in
      let rec run x waiting =
        if x.at = Array.length x.code.nodes then begin
          let v = x.results.(x.at - 1) in
          match waiting with
          | [] -> v
          | y :: rest ->
              b.calls <- Keys.add x.key v b.calls;
              run y rest
        end
        else begin
          let n = x.code.nodes.(x.at) in
          let pos = if waiting = [] then n.pos else f.nodes.(first.at).pos in
          let r i = x.results.(i) in
          let gives v =
            x.results.(x.at) <- v;
            x.at <- x.at + 1;
            run x waiting
          in
          match n.what with
          | Literal (l, _) -> gives (of_literal b l)
          | Parameter i -> gives x.given.(i)
          | Variable v -> gives (variables v.place)
          | Group i -> gives (r i)
          | Unary (op, a) -> gives (operation b op pos (r a))
          | Binary (op, a, c) -> gives (operation b op pos (r a) ~y:(r c))
          | Ternary (op, a, c, d) -> gives (operation b op pos (r a) ~y:(r c) ~z:(r d))
          | In_set (a, set) -> gives (operation b ~set In pos (r a))
          | Has v -> gives (operation b Has pos (variables v.place))
          | Default (v, l, _) -> gives (operation b Default pos (variables v.place) ~y:(of_literal b l))
          | Call (fn, args) -> (
              let given = List.map r args in
              List.iter (check_integer b pos) given;
              let key = fn.number :: List.map (fun v -> v.n) given in
              match Keys.find_opt key b.calls with
              | Some v -> gives v
              | None ->
                  if not b.paid then Load_cost.pay b.cost pos fn.body.size;
                  Load_cost.step b.cost fn.body.size;
                  run (frame fn.body (Array.of_list given) key) (x :: waiting))
        end
      in
      run first []

(* ── what a program does ── *)

(* Marks the values that the results need, through all operations. *)
let need b (results : value list) =
  List.iter (fun v -> v.used <- true) results;
  List.iter
    (fun v ->
      match v.from with
      | Operation { op; a; b; c; _ } when v.used -> (
          match op with
          | Has -> a.asked <- true
          | Default ->
              a.asked <- true;
              a.used <- true;
              b.used <- true
          | op -> List.iter (fun x -> x.used <- true) (operands op a b c))
      | _ -> ())
    b.values

(* The operations (§7.4) of those needed. *)
let count_operations b =
  List.fold_left
    (fun n v -> match v.from with Operation { set; _ } when v.used -> n + (match set with Some s -> s.lookup | None -> 1) | _ -> n)
    0 b.values

(* What the operations needed take for each character of the arguments they
   read (§7.5). *)
let count_steps b (add : int -> int -> unit) =
  List.iter
    (fun v ->
      match v.from with
      | Operation { op; a; b; c; set } when v.used ->
          let reads x =
            x.owner >= 0
            && match x.vkind with Text | Only_compared (Any_int | Decimal) -> true | Only_compared Uint64 -> op = In | _ -> false
          in
          let owners l = List.sort_uniq Int.compare (List.filter_map (fun x -> if reads x then Some x.owner else None) l) in
          (match op with
          | Eq | Ne | Lt | Le | Gt | Ge -> List.iter (fun o -> add o 1) (owners [ a; b ])
          | Range -> List.iter (fun o -> add o 1) (owners [ a; b; c ])
          | In -> List.iter (fun o -> add o (Option.get set).lookup) (owners [ a ])
          | Len -> if a.from = Argument && a.vkind = Text then add a.owner 1
          | _ -> ())
      | _ -> ())
    b.values
