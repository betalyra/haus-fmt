(* Patterns as position automata (rules.md §5.5, §9.6): character sets, the
   expansion of a pattern, Glushkov's automaton with the tags crossed on its
   edges, the exact ambiguity check, the check that a tag clause accepts only
   tags (§4.3), and the one-pass matcher. *)

(* ── character sets: sorted, disjoint, non-adjacent ranges of code points ── *)

module Cset = struct
  type t = (int * int) list

  let range a b : t = [ (a, b) ]
  let single c : t = [ (c, c) ]

  let union (a : t) (b : t) : t =
    let sorted = List.sort compare (a @ b) in
    let rec merge acc = function
      | [] -> List.rev acc
      | (lo, hi) :: rest -> (
          match acc with
          | (plo, phi) :: acc' when lo <= phi + 1 -> merge ((plo, max hi phi) :: acc') rest
          | _ -> merge ((lo, hi) :: acc) rest)
    in
    merge [] sorted

  let rec intersects (a : t) (b : t) =
    match (a, b) with
    | [], _ | _, [] -> false
    | (alo, ahi) :: ra, (blo, bhi) :: rb ->
        if ahi < blo then intersects ra b else if bhi < alo then intersects a rb else true

  let subset (a : t) (b : t) = List.for_all (fun (lo, hi) -> List.exists (fun (blo, bhi) -> blo <= lo && hi <= bhi) b) a

  let digit = range 48 57
  let upper = range 65 90
  let lower = range 97 122
  let alpha = union upper lower
  let alnum = union digit alpha
  let tag_chars = union alnum (single 95)
end

(* ── the expansion (§5.5) ── *)

(* Positions and tags are numbered as they are made, each with its own
   number, also in copies; the post-order of the tags is the order in which
   they are finished. *)
type x =
  | XEps
  | XPos of int
  | XSeq of x list
  | XAlt of x list
  | XOpt of x
  | XStar of x
  | XTag of int * x

type builder = { mutable sets : Cset.t list; mutable npos : int; mutable ntags : int; mutable post : int list }

let builder () = { sets = []; npos = 0; ntags = 0; post = [] }

let position b set =
  b.sets <- set :: b.sets;
  b.npos <- b.npos + 1;
  XPos (b.npos - 1)

(* A tag around what [inner] expands; [on_tag] learns the tag's number first. *)
let tag b (on_tag : int -> unit) (inner : unit -> x) =
  let i = b.ntags in
  b.ntags <- i + 1;
  on_tag i;
  let body = inner () in
  b.post <- i :: b.post;
  XTag (i, body)

(* ── Glushkov's automaton with tags, and ambiguity ── *)

exception Ambiguous

type events = int array  (** tag events: 2i opens tag i, 2i+1 closes it *)

type auto = {
  ntags : int;
  post : int array;  (** the tags in post-order: innermost first, left to right *)
  sets : Cset.t array;
  ascii : Bytes.t array;  (** per position, 128 flags: does its set hold this ASCII character? *)
  edges : (int * events) array array;  (** per state (the positions, then the start), its edges *)
  final : events option array;  (** per state, the tags crossed after its last character *)
}

let start a = Array.length a.sets

type gl = { null : int list option; first : (int * int list) list; last : (int * int list) list }

(* Builds the automaton of [x]; [Ambiguous] when two readings of one text
   differ in an edge or in the tags after the last position (§5.5). Within
   one subexpression, two empty readings, or one position entered or left
   with two tag sequences, make two readings of some text: every
   subexpression takes part in some reading, as no part of a pattern is
   empty. *)
let build (b : builder) (x : x) : auto =
  let n = b.npos in
  let follow = Array.make (n + 1) [] in
  let add_edge p q t =
    match List.assoc_opt q follow.(p) with
    | Some t' -> if t' <> t then raise Ambiguous
    | None -> follow.(p) <- (q, t) :: follow.(p)
  in
  let unique l =
    let rec go seen = function
      | [] -> ()
      | (p, t) :: rest -> (
          match List.assoc_opt p seen with
          | Some t' -> if t' <> t then raise Ambiguous else go seen rest
          | None -> go ((p, t) :: seen) rest)
    in
    go [] l;
    l
  in
  let rec gl (x : x) : gl =
    match x with
    | XEps -> { null = Some []; first = []; last = [] }
    | XPos p -> { null = None; first = [ (p, []) ]; last = [ (p, []) ] }
    | XSeq parts -> (
        match parts with
        | [] -> gl XEps
        | first :: rest ->
            List.fold_left
              (fun a x ->
                let c = gl x in
                List.iter (fun (p, t) -> List.iter (fun (q, u) -> add_edge p q (t @ u)) c.first) a.last;
                {
                  null = (match (a.null, c.null) with Some s, Some u -> Some (s @ u) | _ -> None);
                  first = (match a.null with Some s -> a.first @ List.map (fun (q, u) -> (q, s @ u)) c.first | None -> a.first);
                  last = (match c.null with Some u -> c.last @ List.map (fun (p, t) -> (p, t @ u)) a.last | None -> c.last);
                })
              (gl first) rest)
    | XAlt parts ->
        List.fold_left
          (fun a x ->
            let c = gl x in
            let null =
              match (a.null, c.null) with
              | Some s, Some u -> if s <> u then raise Ambiguous else Some s
              | Some s, None | None, Some s -> Some s
              | None, None -> None
            in
            { null; first = unique (a.first @ c.first); last = unique (a.last @ c.last) })
          { null = None; first = []; last = [] }
          parts
    | XOpt y ->
        let c = gl y in
        (match c.null with Some (_ :: _) -> raise Ambiguous | _ -> ());
        { c with null = Some [] }
    | XStar y ->
        let c = gl y in
        (match c.null with Some (_ :: _) -> raise Ambiguous | _ -> ());
        List.iter (fun (p, t) -> List.iter (fun (q, u) -> add_edge p q (t @ u)) c.first) c.last;
        { c with null = Some [] }
    | XTag (i, y) ->
        let c = gl y in
        let o = 2 * i and cl = (2 * i) + 1 in
        {
          null = Option.map (fun s -> (o :: s) @ [ cl ]) c.null;
          first = List.map (fun (p, t) -> (p, o :: t)) c.first;
          last = List.map (fun (p, t) -> (p, t @ [ cl ])) c.last;
        }
  in
  let g = gl x in
  List.iter (fun (q, t) -> add_edge n q t) g.first;
  let sets = Array.of_list (List.rev b.sets) in
  let ascii =
    Array.map
      (fun set ->
        let f = Bytes.make 128 '\000' in
        List.iter (fun (lo, hi) -> for c = lo to min hi 127 do Bytes.set f c '\001' done) set;
        f)
      sets
  in
  let final = Array.make (n + 1) None in
  List.iter (fun (p, t) -> final.(p) <- Some (Array.of_list t)) g.last;
  final.(n) <- Option.map Array.of_list g.null;
  {
    ntags = b.ntags;
    post = Array.of_list (List.rev b.post);
    sets;
    ascii;
    edges = Array.map (fun l -> Array.of_list (List.rev_map (fun (q, t) -> (q, Array.of_list t)) l)) follow;
    final;
  }

(* Two different paths that read one text and both end in a final state
   (§5.5): pairs of states reached on the same text, and whether the two
   paths have differed. A pair is canonical with the smaller state first. *)
let ambiguous (a : auto) =
  let n = Array.length a.sets in
  let states = n + 1 in
  let meets = Hashtbl.create 64 in
  let intersect p q =
    if p = q then true
    else
      let k = (min p q * states) + max p q in
      match Hashtbl.find_opt meets k with
      | Some r -> r
      | None ->
          let r = Cset.intersects a.sets.(p) a.sets.(q) in
          Hashtbl.replace meets k r;
          r
  in
  let seen = Hashtbl.create 256 in
  let queue = Queue.create () in
  let push p q d =
    let p, q = if p <= q then (p, q) else (q, p) in
    let key = (((p * states) + q) * 2) + if d then 1 else 0 in
    if not (Hashtbl.mem seen key) then begin
      Hashtbl.replace seen key ();
      Queue.push (p, q, d) queue
    end
  in
  push n n false;
  let found = ref false in
  while (not !found) && not (Queue.is_empty queue) do
    let p, q, d = Queue.pop queue in
    if d && a.final.(p) <> None && a.final.(q) <> None then found := true
    else begin
      let ep = a.edges.(p) and eq = a.edges.(q) in
      Array.iteri
        (fun i (p', t1) ->
          Array.iteri
            (fun j (q', t2) ->
              (* on a pair not yet apart (p = q), each unordered pair of edges once *)
              if (d || p <> q || j >= i) && intersect p' q' then
                push p' q' (d || p <> q || p' <> q' || t1 <> t2))
            eq)
        ep
    end
  done;
  !found

(* Every text accepted is a tag, [A-Z][A-Za-z0-9_]*, and not empty (§4.3). *)
let only_tags (a : auto) =
  let n = Array.length a.sets in
  a.final.(n) = None
  && Array.for_all (fun (q, _) -> Cset.subset a.sets.(q) Cset.upper) a.edges.(n)
  && Array.for_all
       (fun i -> Array.for_all (fun (q, _) -> Cset.subset a.sets.(q) Cset.tag_chars) a.edges.(i))
       (Array.init n Fun.id)

(* ── matching (§9.2, §9.6) ── *)

let mem (a : auto) q c =
  if c < 128 then Bytes.unsafe_get a.ascii.(q) c = '\001'
  else List.exists (fun (lo, hi) -> lo <= c && c <= hi) a.sets.(q)

(* One code point of [s] at byte [i]: the code point and the next byte.
   [s] is valid UTF-8. *)
let next_cp s i =
  let c = Char.code (String.unsafe_get s i) in
  if c < 0x80 then (c, i + 1)
  else if c < 0xE0 then (((c land 0x1F) lsl 6) lor (Char.code s.[i + 1] land 0x3F), i + 2)
  else if c < 0xF0 then
    (((c land 0x0F) lsl 12) lor ((Char.code s.[i + 1] land 0x3F) lsl 6) lor (Char.code s.[i + 2] land 0x3F), i + 3)
  else
    ( ((c land 0x07) lsl 18)
      lor ((Char.code s.[i + 1] land 0x3F) lsl 12)
      lor ((Char.code s.[i + 2] land 0x3F) lsl 6)
      lor (Char.code s.[i + 3] land 0x3F),
      i + 4 )

let no_caps = [||]

let apply caps (ev : events) at =
  if Array.length ev = 0 then caps
  else begin
    let c = Array.copy caps in
    Array.iter (fun e -> Array.unsafe_set c e at) ev;
    c
  end

(* Matches [s] in one pass, keeping at most one path per position: the tags'
   byte offsets of the one reading (open, close; -1 for a tag that took no
   part), or [None] when the pattern doesn't accept [s]. *)
let run (a : auto) (s : string) : int array option =
  let n = Array.length a.sets in
  let len = String.length s in
  let init = if a.ntags = 0 then no_caps else Array.make (2 * a.ntags) (-1) in
  let cur_p = Array.make (n + 1) 0 and cur_c = Array.make (n + 1) init in
  let nxt_p = Array.make (n + 1) 0 and nxt_c = Array.make (n + 1) init in
  let stamp = Array.make (n + 1) (-1) in
  cur_p.(0) <- n;
  let ncur = ref 1 and i = ref 0 and step = ref 0 in
  while !ncur > 0 && !i < len do
    let c, i' = next_cp s !i in
    let nn = ref 0 in
    for k = 0 to !ncur - 1 do
      let p = Array.unsafe_get cur_p k in
      let caps = Array.unsafe_get cur_c k in
      let es = Array.unsafe_get a.edges p in
      for e = 0 to Array.length es - 1 do
        let q, ev = Array.unsafe_get es e in
        if Array.unsafe_get stamp q <> !step && mem a q c then begin
          Array.unsafe_set stamp q !step;
          Array.unsafe_set nxt_p !nn q;
          Array.unsafe_set nxt_c !nn (apply caps ev !i);
          incr nn
        end
      done
    done;
    Array.blit nxt_p 0 cur_p 0 !nn;
    Array.blit nxt_c 0 cur_c 0 !nn;
    ncur := !nn;
    i := i';
    incr step
  done;
  if !i < len then None
  else begin
    let result = ref None in
    for k = 0 to !ncur - 1 do
      match a.final.(cur_p.(k)) with
      | Some ev when !result = None -> result := Some (apply cur_c.(k) ev len)
      | _ -> ()
    done;
    !result
  end
