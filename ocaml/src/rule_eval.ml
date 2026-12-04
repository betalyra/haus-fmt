(* Checking a value with a loaded rule (rules.md §9): the compiled form of a
   rule, built by [Rule_load], and its evaluation. Conditions are closures
   over a frame, the values of a clause's binder names and captures.
   Integers are exact: OCaml's own (63-bit) where the intervals of §6.5 show
   every value within them, else 64-bit. *)

(* A compared-only number (§6.6). *)
type num =
  | Big of string  (** an Int or UInt64: its decimal digits, with '-' *)
  | Dec of string  (** a Decimal: its normalized literal *)
  | Flt of float

type value =
  | I of int  (** an integer, where every integer of its clause fits 63 bits *)
  | L of int64  (** an integer, elsewhere *)
  | T of string  (** a text (UTF-8) *)
  | S of string * int * int  (** a text captured: the bytes of a string from an offset, of a length *)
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

(* ── texts ── *)

let text_length = function
  | T s -> length s
  | S (s, o, l) ->
      let n = ref 0 in
      for i = o to o + l - 1 do if Char.code (String.unsafe_get s i) land 0xC0 <> 0x80 then incr n done;
      !n
  | _ -> 0

let text_parts = function T s -> (s, 0, String.length s) | S (s, o, l) -> (s, o, l) | _ -> ("", 0, 0)

(* Texts are equal when their code points are (§6.2): their UTF-8 bytes. *)
let text_equal a b =
  match (a, b) with
  | T x, T y -> String.equal x y
  | _ ->
      let x, xo, xl = text_parts a and y, yo, yl = text_parts b in
      xl = yl
      &&
      let rec go i = i >= xl || (String.unsafe_get x (xo + i) = String.unsafe_get y (yo + i) && go (i + 1)) in
      go 0

let text_is v (lit : string) =
  match v with
  | T x -> String.equal x lit
  | S (x, o, l) ->
      l = String.length lit
      &&
      let rec go i = i >= l || (String.unsafe_get x (o + i) = String.unsafe_get lit i && go (i + 1)) in
      go 0
  | _ -> false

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

(* Whether the text [v] has at most [k] code points, counting no further than
   needed: one of at most [k] bytes has. *)
let at_most v k =
  if k < 0 then false
  else
    match v with
    | T s -> not (longer_than s k)
    | S (s, o, l) ->
        l <= k
        ||
        let count = ref 0 and i = ref o in
        while !count <= k && !i < o + l do
          if Char.code (String.unsafe_get s !i) land 0xC0 <> 0x80 then incr count;
          incr i
        done;
        !count <= k
    | _ -> true

(* ── patterns ── *)

type failure = string

(* How a capture's value is held: a text, or an integer as [I] or [L]. *)
type held = Text | Native | Wide

(* What happens after the match for a tag that took part (§9.2, step 3). *)
type action =
  | Capture of (int * int) option
      (** a capture, with its range if an integer capture (clamped to OCaml's
          integers: its value has at most 18 digits) *)
  | Use of use  (** a use of a named pattern with conditions *)

and use = {
  slots : int;  (** the size of its frame *)
  caps : (int * int * held) list;  (** its own captures: tag, slot, how held *)
  uconds : (frame -> bool) list * string option list;  (** its conditions and their messages *)
}

type matcher = {
  auto : Rule_auto.auto;
  bound : int option;  (** length first (§9.2) *)
  actions : action array;  (** per tag *)
  visible : (int * int * held) list;  (** the captures the clause sees: tag, slot, how held *)
}

(* The digits of s from o to c as a number (at most 18 digits). *)
let digits s o c =
  let v = ref 0 in
  for i = o to c - 1 do v := (!v * 10) + (Char.code (String.unsafe_get s i) - 48) done;
  !v

let capture_value s (caps : int array) tag held =
  let o = Array.unsafe_get caps (2 * tag) and c = Array.unsafe_get caps ((2 * tag) + 1) in
  if o < 0 then Absent
  else
    match held with
    | Text -> S (s, o, c - o)
    | Native -> I (digits s o c)
    | Wide -> L (Int64.of_int (digits s o c))

(* A domain's buffers for the automata; a check never nests another. *)
type frames = { auto : Rule_auto.scratch }

let frames = Domain.DLS.new_key (fun () -> { auto = Rule_auto.scratch () })

(* A frame of a clause or of a named pattern's conditions: made for each
   check, so that it is young, and storing a capture's value (a fresh block)
   into it needs no write barrier's remembered set, as a frame kept between
   checks in the major heap would. *)
let new_frame n : frame =
  (* small ones are allocated inline: Array.make calls into the runtime *)
  match n with
  | 0 -> [||]
  | 1 -> [| Absent |]
  | 2 -> [| Absent; Absent |]
  | 3 -> [| Absent; Absent; Absent |]
  | 4 -> [| Absent; Absent; Absent; Absent |]
  | 5 -> [| Absent; Absent; Absent; Absent; Absent |]
  | 6 -> [| Absent; Absent; Absent; Absent; Absent; Absent |]
  | 7 -> [| Absent; Absent; Absent; Absent; Absent; Absent; Absent |]
  | 8 -> [| Absent; Absent; Absent; Absent; Absent; Absent; Absent; Absent |]
  | n -> Array.make n Absent

let no_otherwise = "does not match"
let out_of_range = "a capture is out of its range"
let no_hold = "a condition does not hold"

(* Matches [s], runs the post-order checks and fills the clause's frame with
   the captures it sees; the message of the first failure. [length_first]
   is off for a tag clause. *)
(* The captures of a use of a named pattern, into its frame. *)
let rec fill_frame f s caps = function
  | [] -> ()
  | (tag, slot, held) :: rest ->
      Array.unsafe_set f slot (capture_value s caps tag held);
      fill_frame f s caps rest

let rec use_conds f (cs : (frame -> bool) list) (ms : string option list) otherwise =
  match (cs, ms) with
  | c :: cs, o :: ms ->
      if c f then use_conds f cs ms otherwise
      else Some (match o with Some o -> o | None -> ( match otherwise with Some o -> o | None -> no_hold))
  | _ -> None

(* The post-order checks (§9.2, step 3): the tags of [post] from [k] on. *)
let rec post_order fr (m : matcher) post k s caps otherwise =
  if k >= Array.length post then None
  else
    let t = Array.unsafe_get post k in
    if Array.unsafe_get caps (2 * t) < 0 then post_order fr m post (k + 1) s caps otherwise
    else
      match Array.unsafe_get m.actions t with
      | Capture None -> post_order fr m post (k + 1) s caps otherwise
      | Capture (Some (lo, hi)) ->
          let v = digits s caps.(2 * t) caps.((2 * t) + 1) in
          if lo <= v && v <= hi then post_order fr m post (k + 1) s caps otherwise
          else Some (match otherwise with Some o -> o | None -> out_of_range)
      | Use u -> (
          let f = new_frame u.slots in
          fill_frame f s caps u.caps;
          match use_conds f (fst u.uconds) (snd u.uconds) otherwise with
          | None -> post_order fr m post (k + 1) s caps otherwise
          | r -> r)

(* Matches [s], runs the post-order checks and fills the clause's frame with
   the captures it sees; the message of the first failure. [length_first]
   is off for a tag clause. *)
let match_text fr (m : matcher) ~(length_first : bool) (otherwise : string option) (s : string) (frame : frame) :
    failure option =
  match m.bound with
  | Some n when length_first && longer_than s n -> Some (Printf.sprintf "longer than %d characters" n)
  | _ -> (
      if not (Rule_auto.matches fr.auto m.auto s) then Some (match otherwise with Some o -> o | None -> no_otherwise)
      else
        let caps = fr.auto.caps in
          match post_order fr m m.auto.post 0 s caps otherwise with
          | None ->
              fill_frame frame s caps m.visible;
              None
          | r -> r)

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

let rec run_steps fr f = function
  | [] -> None
  | Is (slot, m, o) :: rest -> (
      match get f slot with
      | T s -> ( match match_text fr m ~length_first:true o s f with None -> run_steps fr f rest | r -> r)
      | _ -> run_steps fr f rest)
  | Cond (cond, nans, msg) :: rest ->
      if (match nans with [] -> false | _ -> List.exists (is_nan f) nans) || not (cond f) then Some msg
      else run_steps fr f rest

let run_clause fr (c : clause) args : failure option =
  let f = new_frame c.slots in
  if not (c.bind args f) then None else run_steps fr f c.steps

(* The tag clause on a tag without payload (an `@TYPE` line). *)
let check_tag (r : rule) (tag : string) : failure option =
  match r.tag_clause with
  | None -> None
  | Some tc -> match_text (Domain.DLS.get frames) tc.tmatch ~length_first:false tc.totherwise tag [||]

let rec clause_of tag = function [] -> None | (t, c) :: rest -> if String.equal t tag then Some c else clause_of tag rest

(* The rule of a value (§9.1): the tag clause, then its case's clause. *)
let check (r : rule) (v : Decoded.t) : failure option =
  let fr = Domain.DLS.get frames in
  let tag_result =
    match r.tag_clause with
    | None -> None
    | Some tc -> (
        match v with
        | Decoded.Case (tag, [], _) | Decoded.Unknown (tag, []) -> match_text fr tc.tmatch ~length_first:false tc.totherwise tag [||]
        | _ -> Some (Option.value tc.totherwise ~default:no_otherwise))
  in
  match tag_result with
  | Some _ -> tag_result
  | None -> (
      match v with
      | Decoded.Case (tag, args, _) -> ( match clause_of tag r.clauses with Some c -> run_clause fr c args | None -> None)
      | _ -> None)
