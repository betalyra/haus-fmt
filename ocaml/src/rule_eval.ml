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
   allows, is more than §6.5 checked for, and what the operations of a clause
   make of it has no bound of 128 bits or of any fixed width: a check that
   meets one counts in these. A sign, and limbs of 30 bits, the lowest first,
   the last of them not zero; zero has none and isn't negative. *)
module Big = struct
  type t = { neg : bool; limbs : int array }

  let bits = 30
  let mask = (1 lsl bits) - 1
  let limb x i = if i < Array.length x then x.(i) else 0

  (* Without the zeros at the top. *)
  let make neg limbs =
    let rec size n = if n > 0 && limbs.(n - 1) = 0 then size (n - 1) else n in
    let n = size (Array.length limbs) in
    { neg = neg && n > 0; limbs = Array.sub limbs 0 n }

  let of_int64 x =
    let neg = Int64.compare x 0L < 0 in
    let m = if neg then Int64.neg x else x in  (* -2^63 stays, and is 2^63 as an unsigned number *)
    make neg (Array.init 3 (fun i -> Int64.to_int (Int64.shift_right_logical m (bits * i)) land mask))

  (* The number modulo 2^64: itself if it fits. *)
  let to_int64 x =
    let m = Array.fold_right (fun l acc -> Int64.logor (Int64.shift_left acc bits) (Int64.of_int l)) x.limbs 0L in
    if x.neg then Int64.neg m else m

  let compare_limbs a b =
    let rec go i = if i < 0 then 0 else match Int.compare a.(i) b.(i) with 0 -> go (i - 1) | c -> c in
    match Int.compare (Array.length a) (Array.length b) with 0 -> go (Array.length a - 1) | c -> c

  let compare a b =
    match (a.neg, b.neg) with
    | false, false -> compare_limbs a.limbs b.limbs
    | true, true -> compare_limbs b.limbs a.limbs
    | false, true -> 1
    | true, false -> -1

  let fits x = compare x (of_int64 (to_int64 x)) = 0
  let neg x = make (not x.neg) x.limbs

  (* a + sign·b, limb by limb; not below 0. The shift rounds down, so a carry can be -1. *)
  let sum a sign b =
    let carry = ref 0 in
    Array.init (max (Array.length a) (Array.length b) + 1) (fun i ->
        let x = limb a i + (sign * limb b i) + !carry in
        carry := x asr bits;
        x land mask)

  let add a b =
    if a.neg = b.neg then make a.neg (sum a.limbs 1 b.limbs)
    else if compare_limbs a.limbs b.limbs >= 0 then make a.neg (sum a.limbs (-1) b.limbs)
    else make b.neg (sum b.limbs (-1) a.limbs)

  let sub a b = add a (neg b)

  let mul a b =
    let n = Array.length a.limbs and m = Array.length b.limbs in
    let r = Array.make (n + m) 0 in
    for i = 0 to n - 1 do
      let carry = ref 0 in
      for j = 0 to m - 1 do
        let x = r.(i + j) + (a.limbs.(i) * b.limbs.(j)) + !carry in
        r.(i + j) <- x land mask;
        carry := x lsr bits
      done;
      r.(i + m) <- !carry
    done;
    make (a.neg <> b.neg) r

  (* Rounded down, and what is left, by a positive [k] of 64 bits. *)
  let div_mod a k =
    let n = Array.length a.limbs in
    let q = Array.make n 0 and r = ref 0L in
    for i = (n * bits) - 1 downto 0 do
      let l = i / bits and at = i mod bits in
      r := Int64.logor (Int64.shift_left !r 1) (Int64.of_int ((a.limbs.(l) lsr at) land 1));
      if Int64.unsigned_compare !r k >= 0 then begin
        r := Int64.sub !r k;
        q.(l) <- q.(l) lor (1 lsl at)
      end
    done;
    let q = make a.neg q in
    if a.neg && not (Int64.equal !r 0L) then (sub q (of_int64 1L), Int64.sub k !r) else (q, !r)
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

(* A clause that reads nothing of a value, such as each one for a case without
   payload, holds for all of them or for none: its outcome is worked out when
   the schema is loaded, and takes no operation of a check (§7.4). *)
type 'tag case = Reads of 'tag clause | Always of string option

type 'tag rule = { tag_clause : 'tag clause option;  (** its text is in the text slot 0 *) cases : 'tag case Cases.t }

(* ── the slots of a check ── *)

type frame = {
  i : Bytes.t;
  t : text array;
  d : decimal array;
  f : float array;
  mutable big : Big.t array;  (** the integers again, exact, if [wide]; [i] has them modulo 2^64 then *)
  mutable wide : bool;
  mutable steps : int;  (** at most, those of the check; characters counted as bytes *)
}

let make_frame c =
  {
    i = Bytes.make (8 * c.ints) '\000';
    t = (match c.texts with 0 -> [||] | 1 -> [| no_text |] | n -> Array.make n no_text);
    d = (if c.decimals = 0 then [||] else Array.make c.decimals zero);
    f = (if c.floats = 0 then [||] else Array.make c.floats 0.);
    big = [||];
    wide = false;
    steps = c.operations;
  }

let[@inline] int c fr k = if k >= 0 then Bytes.get_int64_ne fr.i (8 * k) else Bytes.get_int64_ne c.const_ints (8 * lnot k)
let[@inline] text c fr k = if k >= 0 then fr.t.(k) else c.const_texts.(lnot k)
let[@inline] decimal c fr k = if k >= 0 then fr.d.(k) else c.const_decimals.(lnot k)
let[@inline] float c fr k = if k >= 0 then fr.f.(k) else c.const_floats.(lnot k)

let[@inline] set_int fr k (v : int64) =
  Bytes.set_int64_ne fr.i (8 * k) v;
  if fr.wide then fr.big.(k) <- Big.of_int64 v

let[@inline] set_bool fr k b = set_int fr k (Int64.of_int (Bool.to_int b))

(* From here on the integers of the check have any size. *)
let widen fr =
  if not fr.wide then begin
    fr.big <- Array.init (Bytes.length fr.i / 8) (fun k -> Big.of_int64 (Bytes.get_int64_ne fr.i (8 * k)));
    fr.wide <- true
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
  let get k = if k >= 0 then fr.big.(k) else Big.of_int64 (int c fr k) in
  let put v =
    Bytes.set_int64_ne fr.i (8 * x.dst) (Big.to_int64 v);
    fr.big.(x.dst) <- v
  in
  match x.op with
  | Neg -> put (Big.neg (get x.a))
  | Add -> put (Big.add (get x.a) (get x.b))
  | Sub -> put (Big.sub (get x.a) (get x.b))
  | Mul -> put (Big.mul (get x.a) (get x.b))
  | Div -> put (fst (Big.div_mod (get x.a) (int c fr x.b)))
  | Mod -> set_int fr x.dst (snd (Big.div_mod (get x.a) (int c fr x.b)))
  | If -> put (get (if Int64.equal (int c fr x.a) 0L then x.c else x.b))
  | Range -> set_bool fr x.dst (Big.compare (get x.b) (get x.a) <= 0 && Big.compare (get x.a) (get x.c) <= 0)
  | In -> set_bool fr x.dst (Big.fits (get x.a) && member Int64.compare x.set.ints (int c fr x.a))
  | Not | And | Or -> set_int fr x.dst (int_op x.op (int c fr x.a) (int c fr x.b) 0L)
  | op -> set_bool fr x.dst (holds op (Big.compare (get x.a) (get x.b)))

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

let case_of c = if c.binds = [] then Always (fst (run_clause c [])) else Reads c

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
  let case tag args =
    match Cases.find_opt tag rule.cases with Some (Reads c) -> run_clause c args | Some (Always failed) -> (failed, 0) | None -> passes
  in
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
