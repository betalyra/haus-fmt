(* Checking a value with a loaded rule (rules.md §9): the compiled form of a
   rule, built by [Rule_load], and its evaluation. Conditions are closures
   over a frame, the values of a clause's binder names and captures;
   integers are exact 64-bit (the intervals of §6.5 were checked at load). *)

(* A compared-only number (§6.6). *)
type num =
  | Big of string  (** an Int or UInt64: its decimal digits, with '-' *)
  | Dec of string  (** a Decimal: its normalized literal *)
  | Flt of float

type value =
  | I of int64  (** an integer *)
  | T of string  (** a text (UTF-8) *)
  | B of string  (** bytes *)
  | N of num
  | Absent  (** a capture that took no part in the match *)

type frame = value array

let get (f : frame) i = Array.unsafe_get f i

(* ── numbers ── *)

let compare_big a b =
  let neg s = String.length s > 0 && s.[0] = '-' in
  let mag s =
    let s = if neg s then String.sub s 1 (String.length s - 1) else s in
    let i = ref 0 in
    while !i < String.length s - 1 && s.[!i] = '0' do incr i done;
    String.sub s !i (String.length s - !i)
  in
  let cmp_mag x y = if String.length x <> String.length y then compare (String.length x) (String.length y) else compare x y in
  let za = mag a = "0" and zb = mag b = "0" in
  match (neg a && not za, neg b && not zb) with
  | false, false -> cmp_mag (mag a) (mag b)
  | true, true -> cmp_mag (mag b) (mag a)
  | true, false -> -1
  | false, true -> 1

(* A decimal literal as a sign, digits without leading zeros, and a power of
   ten: d × 10^e. Zero has no digits. *)
let decimal (s : string) =
  let neg = String.length s > 0 && s.[0] = '-' in
  let s = if neg then String.sub s 1 (String.length s - 1) else s in
  let mant, exp =
    match String.index_opt s 'e' with
    | Some i -> (String.sub s 0 i, int_of_string (String.sub s (i + 1) (String.length s - i - 1)))
    | None -> (s, 0)
  in
  let digits, exp =
    match String.index_opt mant '.' with
    | Some i ->
        let frac = String.sub mant (i + 1) (String.length mant - i - 1) in
        (String.sub mant 0 i ^ frac, exp - String.length frac)
    | None -> (mant, exp)
  in
  let k = ref 0 in
  while !k < String.length digits && digits.[!k] = '0' do incr k done;
  let digits = String.sub digits !k (String.length digits - !k) in
  (neg && digits <> "", digits, exp)

let compare_decimal a b =
  let na, da, ea = decimal a and nb, db, eb = decimal b in
  let mag () =
    if da = "" || db = "" then compare (da <> "") (db <> "")
    else
      let la = String.length da + ea and lb = String.length db + eb in
      if la <> lb then compare la lb
      else
        let n = max (String.length da) (String.length db) in
        let pad d = d ^ String.make (n - String.length d) '0' in
        compare (pad da) (pad db)
  in
  match (na, nb) with
  | false, false -> mag ()
  | true, true -> -mag ()
  | true, false -> -1
  | false, true -> 1

(* A compared-only number against another of its type, or a literal
   (digits with '-'). *)
let compare_num (a : num) (b : num) =
  match (a, b) with
  | Big x, Big y -> compare_big x y
  | Dec x, Dec y -> compare_decimal x y
  | Flt x, Flt y -> Float.compare (x +. 0.) (y +. 0.)
  | _ -> 0

(* ── integers ── *)

let fdiv a k =
  let q = Int64.div a k in
  if Int64.rem a k <> 0L && Int64.compare a 0L < 0 then Int64.pred q else q

let fmod a k =
  let r = Int64.rem a k in
  if Int64.compare r 0L < 0 then Int64.add r k else r

(* Code points of UTF-8 text. *)
let length s =
  let n = ref 0 in
  String.iter (fun c -> if Char.code c land 0xC0 <> 0x80 then incr n) s;
  !n

(* Whether [s] has more than [n] code points, counting no further. *)
let longer_than s n =
  let len = String.length s in
  if len <= n then false
  else begin
    let count = ref 0 and i = ref 0 in
    while !count <= n && !i < len do
      if Char.code (String.unsafe_get s !i) land 0xC0 <> 0x80 then incr count;
      incr i
    done;
    !count > n
  end

(* ── patterns ── *)

type failure = string

(* What happens after the match for a tag that took part (§9.2, step 3). *)
type action =
  | Capture of (int64 * int64) option  (** a capture, with its range if an integer capture *)
  | Use of use  (** a use of a named pattern with conditions *)

and use = {
  slots : int;  (** the size of its frame *)
  caps : (int * int * bool) list;  (** its own captures: tag, slot, integer *)
  uconds : (frame -> bool) list * string option list;  (** its conditions and their messages *)
}

type matcher = {
  auto : Rule_auto.auto;
  bound : int option;  (** length first (§9.2) *)
  actions : action array;  (** per tag *)
  visible : (int * int * bool) list;  (** the captures the clause sees: tag, slot, integer *)
}

let capture_value s (caps : int array) tag is_int =
  let o = caps.(2 * tag) and c = caps.((2 * tag) + 1) in
  if o < 0 then Absent
  else
    let text = String.sub s o (c - o) in
    if is_int then I (Int64.of_string text) else T text

let no_otherwise = "does not match"
let out_of_range = "a capture is out of its range"
let no_hold = "a condition does not hold"

(* Matches [s], runs the post-order checks and fills the clause's frame with
   the captures it sees; the message of the first failure. [length_first]
   is off for a tag clause. *)
let match_text (m : matcher) ~(length_first : bool) (otherwise : string option) (s : string) (frame : frame) :
    failure option =
  let msg default = match otherwise with Some o -> o | None -> default in
  match m.bound with
  | Some n when length_first && longer_than s n -> Some (Printf.sprintf "longer than %d characters" n)
  | _ -> (
      match Rule_auto.run m.auto s with
      | None -> Some (msg no_otherwise)
      | Some caps ->
          let post = m.auto.post in
          let rec go k =
            if k >= Array.length post then None
            else
              let t = post.(k) in
              if caps.(2 * t) < 0 then go (k + 1)
              else
                match m.actions.(t) with
                | Capture None -> go (k + 1)
                | Capture (Some (lo, hi)) -> (
                    match capture_value s caps t true with
                    | I v when Int64.compare lo v <= 0 && Int64.compare v hi <= 0 -> go (k + 1)
                    | _ -> Some (msg out_of_range))
                | Use u ->
                    let f = Array.make u.slots Absent in
                    List.iter (fun (tag, slot, is_int) -> f.(slot) <- capture_value s caps tag is_int) u.caps;
                    let rec conds cs ms =
                      match (cs, ms) with
                      | c :: cs, o :: ms ->
                          if c f then conds cs ms
                          else Some (match o with Some o -> o | None -> msg no_hold)
                      | _ -> go (k + 1)
                    in
                    conds (fst u.uconds) (snd u.uconds)
          in
          let r = go 0 in
          if r = None then List.iter (fun (tag, slot, is_int) -> frame.(slot) <- capture_value s caps tag is_int) m.visible;
          r)

(* ── clauses and rules ── *)

type step =
  | Is of int * matcher * string option  (** s is p: the slot of s *)
  | Cond of (frame -> bool) * int list * string  (** a condition, the slots of the floats named in it, its message *)

type clause = {
  slots : int;
  bind : Decoded.t list -> frame -> bool;  (** fills the binder names; false when the value doesn't fit *)
  steps : step list;
}

type tag_clause = { tmatch : matcher; totherwise : string option }
type rule = { tag_clause : tag_clause option; clauses : (string * clause) list }

let is_nan (f : frame) i = match get f i with N (Flt x) -> Float.is_nan x | _ -> false

let run_clause (c : clause) args : failure option =
  let f = Array.make c.slots Absent in
  if not (c.bind args f) then None
  else
    let rec go = function
      | [] -> None
      | Is (slot, m, o) :: rest -> (
          match get f slot with
          | T s -> ( match match_text m ~length_first:true o s f with None -> go rest | r -> r)
          | _ -> go rest)
      | Cond (cond, nans, msg) :: rest ->
          if List.exists (is_nan f) nans || not (cond f) then Some msg else go rest
    in
    go c.steps

(* The tag clause on a tag without payload (an `@TYPE` line). *)
let check_tag (r : rule) (tag : string) : failure option =
  match r.tag_clause with
  | None -> None
  | Some tc -> match_text tc.tmatch ~length_first:false tc.totherwise tag [||]

(* The rule of a value (§9.1): the tag clause, then its case's clause. *)
let check (r : rule) (v : Decoded.t) : failure option =
  let tag, args, payload =
    match v with
    | Decoded.Case (t, args, _) -> (t, args, args <> [])
    | Decoded.Unknown (t, args) -> (t, [], args <> [])
    | _ -> ("", [], true)
  in
  let tag_result =
    match r.tag_clause with
    | None -> None
    | Some tc ->
        if payload then Some (Option.value tc.totherwise ~default:no_otherwise)
        else match_text tc.tmatch ~length_first:false tc.totherwise tag [||]
  in
  match tag_result with
  | Some _ -> tag_result
  | None -> (
      match (v, List.assoc_opt tag r.clauses) with
      | Decoded.Case _, Some c -> run_clause c args
      | _ -> None)
