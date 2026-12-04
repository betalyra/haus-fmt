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

(* A state of the lazy DFA (§9.6 allows caching automaton states): a set of
   states of the position automaton, its transitions on ASCII characters
   (-2 not computed yet, -1 none), and its final position (-1 if none). When
   a transition goes from one position to one position, [tevs] holds the
   tags its edge crosses; else [several]. [quick] has the transitions from
   one position to one position that cross no tag (else -1). *)
type dstate = { set : int array; trans : int array; tevs : events array; quick : int array; dfinal : int }

let several : events = [| -1 |]

type dfa = {
  mutable states : dstate array;
      (** read without the lock: the first [count] are the states (the rest
          is room to grow); replaced by a copy when one is added *)
  mutable count : int;
  index : (int array, int) Hashtbl.t;
  lock : Mutex.t;  (** taken to add a state or a transition *)
}

type auto = {
  ntags : int;
  post : int array;  (** the tags in post-order: innermost first, left to right *)
  sets : Cset.t array;
  ascii : Bytes.t array;  (** per position, 128 flags: does its set hold this ASCII character? *)
  edges : (int * events) array array;  (** per state (the positions, then the start), its edges *)
  final : events option array;  (** per state, the tags crossed after its last character *)
  next : (int * events) array array;
      (** per state and ASCII character (state × 128 + c), the edges that read
          it: filled when first needed *)
  preds : (int * events) array array;  (** per position, the edges into it *)
  dfa : dfa;
}

let unset : (int * events) array = [| (-1, [||]) |]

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
    next = Array.make ((n + 1) * 128) unset;
    preds =
      (let pr = Array.make (n + 1) [] in
       Array.iteri (fun p l -> List.iter (fun (q, t) -> pr.(q) <- (p, Array.of_list t) :: pr.(q)) l) follow;
       Array.map Array.of_list pr);
    dfa = { states = [||]; count = 0; index = Hashtbl.create 16; lock = Mutex.create () };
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

(* The edges of state [p] that read [c]. *)
let edges_on (a : auto) p c =
  if c < 128 then begin
    let k = (p * 128) + c in
    let t = Array.unsafe_get a.next k in
    if t != unset then t
    else begin
      let t = Array.of_list (List.filter (fun (q, _) -> mem a q c) (Array.to_list a.edges.(p))) in
      a.next.(k) <- t;
      t
    end
  end
  else Array.of_list (List.filter (fun (q, _) -> mem a q c) (Array.to_list a.edges.(p)))

let copy_apply caps (ev : events) at =
  if Array.length ev = 0 then caps
  else begin
    let c = Array.copy caps in
    Array.iter (fun e -> Array.unsafe_set c e at) ev;
    c
  end

(* Matches [s] by simulating the position automaton, keeping at most one
   path per position: the tags' byte offsets of the one reading (open,
   close; -1 for a tag that took no part), or [None] when the pattern doesn't
   accept [s]. A path's offsets are shared with the paths it forked from and
   copied when it crosses a tag. The fallback of [run]. *)
let run_nfa (a : auto) (s : string) : int array option =
  let n = Array.length a.sets in
  let len = String.length s in
  let caps0 = if a.ntags = 0 then [||] else Array.make (2 * a.ntags) (-1) in
  let cur_p = ref (Array.make (n + 1) 0) and cur_c = ref (Array.make (n + 1) caps0) in
  let nxt_p = ref (Array.make (n + 1) 0) and nxt_c = ref (Array.make (n + 1) caps0) in
  !cur_p.(0) <- n;
  let ncur = ref 1 and i = ref 0 in
  while !ncur > 0 && !i < len do
    let c, i' = next_cp s !i in
    let nn = ref 0 in
    for k = 0 to !ncur - 1 do
      let es = edges_on a !cur_p.(k) c in
      for e = 0 to Array.length es - 1 do
        let q, ev = Array.unsafe_get es e in
        !nxt_p.(!nn) <- q;
        !nxt_c.(!nn) <- copy_apply !cur_c.(k) ev !i;
        incr nn
      done
    done;
    let tp = !cur_p and tc = !cur_c in
    cur_p := !nxt_p; cur_c := !nxt_c; nxt_p := tp; nxt_c := tc;
    ncur := !nn;
    i := i'
  done;
  if !i < len then None
  else begin
    let r = ref None in
    for k = 0 to !ncur - 1 do
      match a.final.(!cur_p.(k)) with
      | Some ev when !r = None -> r := Some (copy_apply !cur_c.(k) ev len)
      | _ -> ()
    done;
    !r
  end

(* ── the lazy DFA ── *)

let max_dfa_states = 4096

(* Under the lock: the number of the DFA state of [set], made if new; -3
   when the cache is full. *)
let intern (a : auto) (set : int array) =
  let d = a.dfa in
  match Hashtbl.find_opt d.index set with
  | Some k -> k
  | None ->
      if d.count >= max_dfa_states then -3
      else begin
        let fin = ref (-1) in
        Array.iter (fun p -> if !fin < 0 && a.final.(p) <> None then fin := p) set;
        let st = { set; trans = Array.make 128 (-2); tevs = Array.make 128 several; quick = Array.make 128 (-1); dfinal = !fin } in
        let k = d.count in
        let states = if k < Array.length d.states then Array.copy d.states else Array.append d.states (Array.make (max 8 k) st) in
        states.(k) <- st;
        d.states <- states;
        d.count <- k + 1;
        Hashtbl.replace d.index set k;
        k
      end

let start_state (a : auto) =
  if a.dfa.count > 0 then 0 else Mutex.protect a.dfa.lock (fun () -> intern a [| Array.length a.sets |])

(* The DFA state after [k] on [c]: -1 when none, -3 when the cache is full. *)
let rec dnext (a : auto) k c =
  let count = a.dfa.count in
  let states = a.dfa.states in
  if k < count && k < Array.length states then begin
    let st = Array.unsafe_get states k in
    let t = if c < 128 then Array.unsafe_get st.trans c else -2 in
    if t >= -1 then t else slow a k c
  end
  else slow a k c

and slow a k c =
  Mutex.protect a.dfa.lock (fun () ->
      let st = a.dfa.states.(k) in
      let t = if c < 128 then st.trans.(c) else -2 in
      if t >= -1 then t
      else begin
        let next = ref [] in
        Array.iter (fun p -> Array.iter (fun (q, _) -> if mem a q c then next := q :: !next) (edges_on a p c)) st.set;
        let set = Array.of_list (List.sort_uniq compare !next) in
        let r = if Array.length set = 0 then -1 else intern a set in
        if c < 128 && r <> -3 then begin
          (if Array.length st.set = 1 && Array.length set = 1 then
             match List.assoc_opt set.(0) (Array.to_list a.edges.(st.set.(0))) with Some ev -> st.tevs.(c) <- ev | None -> ());
          st.trans.(c) <- r;
          if Array.length st.tevs.(c) = 0 then st.quick.(c) <- r
        end;
        r
      end)

(* A domain's buffers for [run]: the DFA states and byte offsets of the
   characters read, and the tags' offsets it returns. *)
type scratch = { mutable sts : int array; mutable offs : int array; mutable caps : int array }

let scratch () = { sts = [||]; offs = [||]; caps = [||] }

(* The code point of a character of two or more bytes, at its lead byte [b]. *)
let wide_cp s i b =
  let at k = Char.code (String.unsafe_get s (i + k)) land 0x3F in
  if b < 0xE0 then ((b land 0x1F) lsl 6) lor at 1
  else if b < 0xF0 then ((b land 0x0F) lsl 12) lor (at 1 lsl 6) lor at 2
  else ((b land 0x07) lsl 18) lor (at 1 lsl 12) lor (at 2 lsl 6) lor at 3

let cp_width b = if b < 0x80 then 1 else if b < 0xE0 then 2 else if b < 0xF0 then 3 else 4

(* The DFA read [s] with its tags' offsets carried along, while every
   transition goes from one position to one position: the final DFA state
   (-1 when none, -3 when the cache is full), or -4 when a transition
   doesn't (then [run] reads [s] again, keeping what the way back needs). *)
let run_single (a : auto) (s : string) (caps : int array) =
  let len = String.length s in
  let cur = ref (start_state a) and i = ref 0 in
  let count = a.dfa.count in
  let states = a.dfa.states in
  let known = Int.min count (Array.length states) in
  while !cur >= 0 && !i < len do
    let b = Char.code (String.unsafe_get s !i) in
    if b >= 0x80 || !cur >= known then cur := -4
    else begin
      let st = Array.unsafe_get states !cur in
      let q = Array.unsafe_get st.quick b in
      if q >= 0 then cur := q
      else begin
        let t = Array.unsafe_get st.trans b in
        let t = if t >= -1 then t else dnext a !cur b in
        if t >= 0 then begin
          let ev = Array.unsafe_get (Array.unsafe_get a.dfa.states !cur).tevs b in
          if ev == several then cur := -4
          else begin
            for e = 0 to Array.length ev - 1 do Array.unsafe_set caps (Array.unsafe_get ev e) !i done;
            cur := t
          end
        end
        else cur := t
      end;
      i := !i + 1
    end
  done;
  !cur

(* Matches [s] in one pass (§9.6): the tags' byte offsets of the one reading
   (open, close; -1 for a tag that took no part), or [None] when the pattern
   doesn't accept [s]. The text is read once by the lazy DFA, the tags
   carried along while the reading is the only path; else they are found on
   the way back, as each position of the one reading has exactly one
   predecessor in the states read (two would make two readings, §5.5). The
   offsets are left in [sc.caps], valid until the next match with [sc]; one
   [sc] serves one match at a time. *)
let matches (sc : scratch) (a : auto) (s : string) : bool =
  let len = String.length s in
  let tags = a.ntags > 0 in
  let nc = 2 * a.ntags in
  if Array.length sc.caps < nc then sc.caps <- Array.make nc (-1);
  let caps = sc.caps in
  for e = 0 to nc - 1 do Array.unsafe_set caps e (-1) done;
  let single = if tags then run_single a s caps else -4 in
  let from_nfa () = match run_nfa a s with Some c -> Array.blit c 0 caps 0 nc; true | None -> false in
  if single <> -4 then begin
    if single = -3 then from_nfa ()
    else if single < 0 then false
    else
      let fin = a.dfa.states.(single).dfinal in
      if fin < 0 then false
      else begin
        (match a.final.(fin) with Some ev -> for e = 0 to Array.length ev - 1 do caps.(ev.(e)) <- len done | None -> ());
        true
      end
  end
  else begin
  if tags && Array.length sc.sts <= len then begin
    sc.sts <- Array.make (len + 16) 0;
    sc.offs <- Array.make (len + 16) 0
  end;
  let sts = sc.sts and offs = sc.offs in
  let cur = ref (start_state a) and i = ref 0 and k = ref 0 in
  (* a snapshot: a state made during this run is read through [dnext] *)
  let count = a.dfa.count in
  let states = a.dfa.states in
  let known = Int.min count (Array.length states) in
  while !cur >= 0 && !i < len do
    let b = Char.code (String.unsafe_get s !i) in
    if tags then begin
      Array.unsafe_set sts !k !cur;
      Array.unsafe_set offs !k !i
    end;
    if b < 0x80 then begin
      let t = if !cur < known then Array.unsafe_get (Array.unsafe_get states !cur).trans b else -2 in
      cur := if t >= -1 then t else dnext a !cur b;
      i := !i + 1
    end
    else begin
      cur := dnext a !cur (wide_cp s !i b);
      i := !i + cp_width b
    end;
    incr k
  done;
  if !cur = -3 then from_nfa ()
  else if !cur < 0 then false
  else
    let fin = a.dfa.states.(!cur).dfinal in
    if fin < 0 then false
    else if not tags then true
    else begin
      for e = 0 to nc - 1 do Array.unsafe_set caps e (-1) done;
      (match a.final.(fin) with
      | Some ev -> for e = 0 to Array.length ev - 1 do caps.(ev.(e)) <- len done
      | None -> ());
      let q = ref fin in
      let states = a.dfa.states in
      for step = !k - 1 downto 0 do
        let ps = Array.unsafe_get a.preds !q in
        let j = ref 0 in
        if Array.length ps > 1 then begin
          let set = states.(Array.unsafe_get sts step).set in
          let member p =
            let lo = ref 0 and hi = ref (Array.length set - 1) and found = ref false in
            while (not !found) && !lo <= !hi do
              let mid = (!lo + !hi) / 2 in
              let x = Array.unsafe_get set mid in
              if x = p then found := true else if x < p then lo := mid + 1 else hi := mid - 1
            done;
            !found
          in
          while not (member (fst (Array.unsafe_get ps !j))) do incr j done
        end;
        let p, ev = Array.unsafe_get ps !j in
        let at = Array.unsafe_get offs step in
        for e = 0 to Array.length ev - 1 do Array.unsafe_set caps (Array.unsafe_get ev e) at done;
        q := p
      done;
      true
    end
  end

(* [matches] with a fresh buffer: the offsets, or [None]. *)
let run (a : auto) (s : string) : int array option =
  let sc = scratch () in
  if matches sc a s then Some (Array.sub sc.caps 0 (2 * a.ntags)) else None
