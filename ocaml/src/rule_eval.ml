(* Checking a value with a loaded rule (rules.md §9). The conditions of a
   clause are a list of operations (§7.2), each done at most once for a
   value, on numbered slots. Integers are 64 bits wide, which the check of
   §6.5 makes exact; they are kept in [Bytes], where they need no box. *)

(* ── numbers that are only compared (§6.6) ── *)

(* An Int, UInt64 or Decimal: 0.digits × 10^point, without zeros at either
   end; zero has no digits. *)
type decimal = { neg : bool; digits : string; point : int }

(* A number literal of haus, or its digits with a sign. Linear in it. *)
let decimal_of s =
  let n = String.length s in
  let neg = n > 0 && s.[0] = '-' in
  let first = if neg then 1 else 0 in
  let stop = Option.value (String.index_opt s 'e') ~default:n in
  let exp = if stop < n then int_of_string (String.sub s (stop + 1) (n - stop - 1)) else 0 in
  let dot = match String.index_opt s '.' with Some i when i < stop -> i | _ -> stop in
  let digit i = s.[i] <> '.' && s.[i] <> '0' in
  let rec from i = if i >= stop || digit i then i else from (i + 1) in
  let rec upto i = if i <= first || digit (i - 1) then i else upto (i - 1) in
  let lo = from first and hi = upto stop in
  if lo >= hi then { neg = false; digits = ""; point = 0 }
  else
    let digits = String.concat "" (String.split_on_char '.' (String.sub s lo (hi - lo))) in
    { neg; digits; point = (exp + if lo < dot then dot - lo else dot + 1 - lo) }

let compare_decimal a b =
  let sign x = if x.digits = "" then 0 else if x.neg then -1 else 1 in
  let sa = sign a and sb = sign b in
  if sa <> sb then Int.compare sa sb
  else
    let size = match Int.compare a.point b.point with 0 -> String.compare a.digits b.digits | c -> c in
    sa * size

(* ── integers beyond 64 bits ── *)

(* [len] of a text longer than the default limit, which only a raised limit
   allows, is more than §6.5 checked for: integers are 128 bits wide then,
   which holds what the operations of a clause can make of any length. *)
module Wide = struct
  type t = { hi : int64; lo : int64 }

  let of_int64 lo = { hi = Int64.shift_right lo 63; lo }
  let fits x = Int64.equal x.hi (Int64.shift_right x.lo 63)

  let add a b =
    let lo = Int64.add a.lo b.lo in
    let carry = if Int64.unsigned_compare lo a.lo < 0 then 1L else 0L in
    { hi = Int64.add (Int64.add a.hi b.hi) carry; lo }

  let neg a = add { hi = Int64.lognot a.hi; lo = Int64.lognot a.lo } (of_int64 1L)
  let sub a b = add a (neg b)
  let compare a b = match Int64.compare a.hi b.hi with 0 -> Int64.unsigned_compare a.lo b.lo | c -> c

  let mul a b =
    let low x = Int64.logand x 0xFFFFFFFFL and high x = Int64.shift_right_logical x 32 in
    let ( * ) = Int64.mul and ( + ) = Int64.add in
    let ll = low a.lo * low b.lo and lh = low a.lo * high b.lo and hl = high a.lo * low b.lo in
    let middle = high ll + low lh + low hl in
    {
      lo = a.lo * b.lo;
      hi = (high a.lo * high b.lo) + high lh + high hl + high middle + (a.hi * b.lo) + (a.lo * b.hi);
    }

  (* Rounded down, and what is left, by a positive [k] of 64 bits. *)
  let div_mod a k =
    let negative = Int64.compare a.hi 0L < 0 in
    let m = if negative then neg a else a in
    let q = ref (of_int64 0L) and r = ref 0L in
    for i = 127 downto 0 do
      let word = if i >= 64 then m.hi else m.lo in
      let bit = Int64.logand (Int64.shift_right_logical word (i land 63)) 1L in
      r := Int64.logor (Int64.shift_left !r 1) bit;
      q := add !q !q;
      if Int64.unsigned_compare !r k >= 0 then begin
        r := Int64.sub !r k;
        q := add !q (of_int64 1L)
      end
    done;
    if not negative then (!q, !r)
    else if Int64.equal !r 0L then (neg !q, 0L)
    else (sub (neg !q) (of_int64 1L), Int64.sub k !r)
end

(* The default text limit, the longest length in the 64-bit check. *)
let max_len = 16 * 1024 * 1024

(* ── programs ── *)

(* A text: how many characters it has once known (-1 before), and the string
   literal of the schema that it is, or -1. *)
type text = { s : string; mutable chars : int; literal : int }

let no_text = { s = ""; chars = 0; literal = -1 }
let zero = { neg = false; digits = ""; point = 0 }

type op =
  | Neg
  | Add
  | Sub
  | Mul
  | Div
  | Mod
  | Eq
  | Ne
  | Lt
  | Le
  | Gt
  | Ge
  | Not
  | And
  | Or
  | If
  | Range
  | Len
  | Has
  | Default
  | In

(* What an operation works on: integers and conditions, or one of the kinds
   that are only compared. *)
type domain = Ints | Texts | Decimals | Floats

module Strings = Set.Make (String)

(* The elements of an `in { … }`, sorted, in the domain it is used in. *)
type set = { ints : int64 array; decimals : decimal array; floats : float array; texts : Strings.t; literals : int array }

let empty_set = { ints = [||]; decimals = [||]; floats = [||]; texts = Strings.empty; literals = [||] }

(* An operand is a slot of its domain or, below 0, the constant [-1 - i] of
   the clause. [Len] in [Ints] is of a slot that holds a length already. *)
type instr = { op : op; dom : domain; a : int; b : int; c : int; dst : int; set : set }

type condition = {
  from : int;
  upto : int;  (** its operations: those of the clause from [from] to [upto], exclusive *)
  result : int;
  nans : int list;  (** the slots of the float arguments named in it (§6.6) *)
  otherwise : string option;
}

(* A text capture that something reads: the slot of its text and that of
   whether it took part, or -1. *)
type taken = { tag : int; slot : int; present : int }

type after =
  | In_range of { tag : int; lo : int; hi : int; slot : int; present : int }
  | Holds of { tag : int; conditions : condition list }  (** a use of a named pattern *)

type 'tag is = {
  text : int;  (** the slot of the text *)
  matcher : 'tag Rule_auto.matcher;
  bound : int option;  (** length first (§9.2) *)
  texts : taken list;
  after : after list;  (** the checks after the match, in their order *)
  message : string option;
}

type 'tag step = Is of 'tag is | Condition of condition
type kind = Text | Byte_string | Collection | Int64 | Number | Float

(* The arguments that a clause reads: [skip] more arguments on, a value or
   those of a nested binder. A value has its slot and the clause's steps for
   each of its characters (§7.5). *)
type bind = { skip : int; read : read }
and read = Value of kind * int * int | Nested of bind list

type 'tag clause = {
  binds : bind list;
  steps : 'tag step list;
  code : instr array;
  ints : int;  (** how many slots of each domain a check has *)
  texts : int;
  decimals : int;
  floats : int;
  const_ints : Bytes.t;
  const_texts : text array;
  const_decimals : decimal array;
  const_floats : float array;
  operations : int;  (** at most, for a value (§7.4) *)
  tag_steps : int;  (** of a tag clause, for each character of the tag *)
}

module Cases = Map.Make (String)

type 'tag rule = { tag_clause : 'tag clause option;  (** its text is in the text slot 0 *) cases : 'tag clause Cases.t }

(* ── the slots of a check ── *)

type frame = {
  i : Bytes.t;
  t : text array;
  d : decimal array;
  f : float array;
  mutable high : Bytes.t;  (** the upper halves of the integers, if [wide] *)
  mutable wide : bool;
  mutable steps : int;  (** at most, those of the check; characters counted as bytes *)
}

let make_frame c =
  {
    i = Bytes.create (8 * c.ints);
    t = (match c.texts with 0 -> [||] | 1 -> [| no_text |] | n -> Array.make n no_text);
    d = (if c.decimals = 0 then [||] else Array.make c.decimals zero);
    f = (if c.floats = 0 then [||] else Array.make c.floats 0.);
    high = Bytes.empty;
    wide = false;
    steps = c.operations;
  }

let[@inline] int c fr k = if k >= 0 then Bytes.get_int64_ne fr.i (8 * k) else Bytes.get_int64_ne c.const_ints (8 * lnot k)
let[@inline] text c fr k = if k >= 0 then fr.t.(k) else c.const_texts.(lnot k)
let[@inline] decimal c fr k = if k >= 0 then fr.d.(k) else c.const_decimals.(lnot k)
let[@inline] float c fr k = if k >= 0 then fr.f.(k) else c.const_floats.(lnot k)

let[@inline] set_int fr k (v : int64) =
  Bytes.set_int64_ne fr.i (8 * k) v;
  if fr.wide then Bytes.set_int64_ne fr.high (8 * k) (Int64.shift_right v 63)

let[@inline] set_bool fr k b = set_int fr k (Int64.of_int (Bool.to_int b))

(* From here on every integer of the check is 128 bits wide. *)
let widen fr =
  if not fr.wide then begin
    fr.high <- Bytes.create (Bytes.length fr.i);
    fr.wide <- true;
    for k = 0 to (Bytes.length fr.i / 8) - 1 do set_int fr k (Bytes.get_int64_ne fr.i (8 * k)) done
  end

let set_length fr k n =
  if n > max_len then widen fr;
  set_int fr k (Int64.of_int n)

(* ── operations ── *)

let floor_div a k =
  let q = Int64.div a k in
  if Int64.compare (Int64.rem a k) 0L < 0 then Int64.pred q else q

let floor_mod a k =
  let r = Int64.rem a k in
  if Int64.compare r 0L < 0 then Int64.add r k else r

let holds op order =
  match op with Eq -> order = 0 | Ne -> order <> 0 | Lt -> order < 0 | Le -> order <= 0 | Gt -> order > 0 | Ge -> order >= 0 | _ -> false

let member compare (sorted : _ array) x =
  let rec go lo hi =
    lo < hi
    &&
    let mid = (lo + hi) / 2 in
    match compare sorted.(mid) x with 0 -> true | c -> if c < 0 then go (mid + 1) hi else go lo mid
  in
  go 0 (Array.length sorted)

(* An operation on integers and conditions. *)
let[@inline] of_bool b = Int64.of_int (Bool.to_int b)

let[@inline] int_op op (a : int64) (b : int64) (c : int64) : int64 =
  match op with
  | Neg -> Int64.neg a
  | Add -> Int64.add a b
  | Sub -> Int64.sub a b
  | Mul -> Int64.mul a b
  | Div -> floor_div a b
  | Mod -> floor_mod a b
  | Not -> Int64.sub 1L a
  | And -> Int64.logand a b
  | Or -> Int64.logor a b
  | If -> if Int64.equal a 0L then c else b
  | Range -> of_bool (Int64.compare b a <= 0 && Int64.compare a c <= 0)
  | op -> of_bool (holds op (Int64.compare a b))

let wide_op c fr x =
  let get k = if k >= 0 then { Wide.hi = Bytes.get_int64_ne fr.high (8 * k); lo = Bytes.get_int64_ne fr.i (8 * k) } else Wide.of_int64 (int c fr k) in
  let put (v : Wide.t) =
    Bytes.set_int64_ne fr.i (8 * x.dst) v.lo;
    Bytes.set_int64_ne fr.high (8 * x.dst) v.hi
  in
  let a = get x.a in
  match x.op with
  | Neg -> put (Wide.neg a)
  | Add -> put (Wide.add a (get x.b))
  | Sub -> put (Wide.sub a (get x.b))
  | Mul -> put (Wide.mul a (get x.b))
  | Div -> put (fst (Wide.div_mod a (int c fr x.b)))
  | Mod -> put (Wide.of_int64 (snd (Wide.div_mod a (int c fr x.b))))
  | If -> put (if Int64.equal a.lo 0L then get x.c else get x.b)
  | Range -> set_bool fr x.dst (Wide.compare (get x.b) a <= 0 && Wide.compare a (get x.c) <= 0)
  | In -> set_bool fr x.dst (Wide.fits a && member Int64.compare x.set.ints a.lo)
  | Not | And | Or -> set_int fr x.dst (int_op x.op a.lo (int c fr x.b) 0L)
  | op -> set_bool fr x.dst (holds op (Wide.compare a (get x.b)))

(* Literals are equal when they are the same one; other texts by their
   lengths first, then their characters. *)
let same_text a b = if a.literal >= 0 && b.literal >= 0 then a.literal = b.literal else String.equal a.s b.s

let characters t =
  if t.chars < 0 then t.chars <- Utf8.length t.s;
  t.chars

let perform c fr x =
  match (x.op, x.dom) with
  | Has, _ -> set_int fr x.dst (int c fr x.a)
  | Default, Texts -> fr.t.(x.dst) <- (if Int64.equal (int c fr x.c) 0L then text c fr x.b else text c fr x.a)
  | Default, _ -> set_int fr x.dst (if Int64.equal (int c fr x.c) 0L then int c fr x.b else int c fr x.a)
  | Len, Texts -> set_length fr x.dst (characters (text c fr x.a))
  | Len, _ -> set_int fr x.dst (int c fr x.a)
  | In, Texts ->
      let t = text c fr x.a in
      set_bool fr x.dst (if t.literal >= 0 then member Int.compare x.set.literals t.literal else Strings.mem t.s x.set.texts)
  | In, Decimals -> set_bool fr x.dst (member compare_decimal x.set.decimals (decimal c fr x.a))
  | In, Floats -> set_bool fr x.dst (member Float.compare x.set.floats (float c fr x.a))
  | op, Texts -> set_bool fr x.dst (same_text (text c fr x.a) (text c fr x.b) = (op = Eq))
  | Range, Decimals ->
      let v = decimal c fr x.a in
      set_bool fr x.dst (compare_decimal (decimal c fr x.b) v <= 0 && compare_decimal v (decimal c fr x.c) <= 0)
  | Range, Floats ->
      let v = float c fr x.a in
      set_bool fr x.dst (float c fr x.b <= v && v <= float c fr x.c)
  | op, Decimals -> set_bool fr x.dst (holds op (compare_decimal (decimal c fr x.a) (decimal c fr x.b)))
  | op, Floats -> set_bool fr x.dst (holds op (Float.compare (float c fr x.a) (float c fr x.b)))
  | _, Ints when fr.wide -> wide_op c fr x
  | In, Ints -> set_bool fr x.dst (member Int64.compare x.set.ints (int c fr x.a))
  | op, Ints ->
      (* operands that the operation doesn't have are slot 0 *)
      set_int fr x.dst (int_op op (int c fr x.a) (int c fr x.b) (int c fr x.c))

(* ── conditions ── *)

let no_match = "does not match"
let out_of_range = "a capture is out of its range"
let no_hold = "a condition does not hold"
let message first second default = match (first, second) with Some m, _ | None, Some m -> m | None, None -> default

(* Does the operations of a condition; a NaN named in it fails it. *)
let condition_holds c fr x =
  (not (List.exists (fun k -> Float.is_nan fr.f.(k)) x.nans))
  && begin
       for k = x.from to x.upto - 1 do perform c fr (Array.get c.code k) done;
       not (Int64.equal (int c fr x.result) 0L)
     end

(* Whether a text has more than [n] characters, counting no further. *)
let longer_than t n =
  let len = String.length t.s in
  if len <= n then false
  else
    let rec go i count =
      if count > n then true
      else if i >= len then begin
        t.chars <- count;
        false
      end
      else go (i + 1) (if Char.code (String.get t.s i) land 0xC0 <> 0x80 then count + 1 else count)
    in
    go 0 0

(* The number that at most 18 digits spell. *)
let digits_value s from upto =
  let rec go i acc = if i >= upto then acc else go (i + 1) ((10 * acc) + Char.code (String.get s i) - 48) in
  go from 0

(* `s is p` after the length first (§9.2): the match, then each capture's
   range and each named pattern's conditions that took part. *)
let match_is c fr is : string option =
  let s = fr.t.(is.text).s in
  let marks = Rule_auto.new_marks (Array.length is.matcher.auto.layout.tag_of) in
  if not (Rule_auto.run is.matcher s marks) then Some (message is.message None no_match)
  else begin
    let took tag = Rule_auto.close_byte marks tag >= 0 in
    let present slot tag = if slot >= 0 then set_bool fr slot (took tag) in
    List.iter
      (fun (x : taken) ->
        present x.present x.tag;
        if x.slot >= 0 && took x.tag then
          let from = Rule_auto.open_byte marks x.tag and upto = Rule_auto.close_byte marks x.tag in
          let chars = Rule_auto.close_char marks x.tag - Rule_auto.open_char marks x.tag in
          fr.t.(x.slot) <- { s = String.sub s from (upto - from); chars; literal = -1 })
      is.texts;
    List.find_map
      (function
        | In_range x ->
            present x.present x.tag;
            if not (took x.tag) then None
            else begin
              let v = digits_value s (Rule_auto.open_byte marks x.tag) (Rule_auto.close_byte marks x.tag) in
              if x.slot >= 0 then set_int fr x.slot (Int64.of_int v);
              if x.lo <= v && v <= x.hi then None else Some (message is.message None out_of_range)
            end
        | Holds x ->
            if not (took x.tag) then None
            else
              List.find_map
                (fun k -> if condition_holds c fr k then None else Some (message k.otherwise is.message no_hold))
                x.conditions)
      is.after
  end

(* The conditions of a clause in source order (§9.1): the message of the
   first that fails. *)
let run_steps c fr =
  List.find_map
    (function
      | Is is -> (
          match is.bound with
          | Some n when longer_than fr.t.(is.text) n -> Some (Printf.sprintf "longer than %d characters" n)
          | _ -> match_is c fr is)
      | Condition x -> if condition_holds c fr x then None else Some (message x.otherwise None no_hold))
    c.steps

(* ── values ── *)

let rec drop n l = if n = 0 then l else match l with [] -> [] | _ :: rest -> drop (n - 1) rest

(* Puts the arguments that something reads in their slots; false for a value
   that isn't of the case. *)
let rec fill fr (args : Decoded.t list) = function
  | [] -> true
  | { skip; read } :: rest -> ( match drop skip args with v :: _ as args -> put fr v read && fill fr args rest | [] -> false)

and put fr (v : Decoded.t) read =
  let reads s steps = fr.steps <- fr.steps + (steps * String.length s) in
  match (read, v) with
  | _, Hosted (_, v) -> put fr v read
  | Nested binds, Case (_, args, _) -> fill fr args binds
  | Value (Text, k, steps), Str s ->
      reads s steps;
      fr.t.(k) <- { s; chars = -1; literal = -1 };
      true
  | Value (Byte_string, k, _), Byt s -> set_length fr k (String.length s); true
  | Value (Collection, k, _), Arr l -> set_length fr k (List.length l); true
  | Value (Collection, k, _), Map l -> set_length fr k (List.length l); true
  | Value (Int64, k, steps), Int s -> (
      reads s steps;
      match Int64.of_string_opt s with Some n -> set_int fr k n; true | None -> false)
  | Value (Number, k, steps), (Int s | Dec s) ->
      reads s steps;
      fr.d.(k) <- decimal_of s;
      true
  | Value (Float, k, _), Float (x, _) -> fr.f.(k) <- x +. 0.; true
  | _ -> false

let passes = (None, 0)

let run_clause c args =
  let fr = make_frame c in
  let failed = if fill fr args c.binds then run_steps c fr else None in
  (failed, fr.steps)

(* The tag clause on the tag of a value without payload (§4.3), without
   length first. *)
let check_tag rule tag =
  match rule.tag_clause with
  | None -> passes
  | Some c ->
      let fr = make_frame c in
      fr.t.(0) <- { s = tag; chars = -1; literal = -1 };
      let failed = run_steps c fr in
      (failed, fr.steps + (c.tag_steps * String.length tag))

(* The rule of a value (§9.1): the tag clause, then its case's clause. The
   message of the failure, or [None] if the value passes, and the steps taken
   (§7.4, §7.5). *)
let check rule (v : Decoded.t) : string option * int =
  let case tag args = match Cases.find_opt tag rule.cases with Some c -> run_clause c args | None -> passes in
  match (v, rule.tag_clause) with
  | Case (tag, args, _), None -> case tag args
  | (Case (_, _ :: _, _) | Unknown (_, _ :: _)), Some { steps = Is is :: _; _ } -> (Some (message is.message None no_match), 0)
  | Case (tag, [], _), Some _ -> (
      match check_tag rule tag with
      | None, steps ->
          let failed, more = case tag [] in
          (failed, steps + more)
      | failed -> failed)
  | Unknown (tag, []), Some _ -> check_tag rule tag
  | _ -> passes
