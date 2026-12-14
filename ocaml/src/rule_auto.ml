(* Patterns as position automata (rules.md §5.5, §9.6): character sets, the
   expansion of a pattern, Glushkov's automaton with the tags crossed on its
   edges, the exact ambiguity check, the check that a tag clause accepts only
   tags (§4.3), and the one-pass matcher. *)

(* ── character sets: sorted, disjoint, non-adjacent ranges of code points ── *)

module Cset = struct
  type t = (int * int) list

  let range a b : t = [ (a, b) ]
  let single c : t = [ (c, c) ]

  (* Two sets merged in one pass, linear in their runs, into maximal runs of
     consecutive code points (rules.md §7.8 counts a set's runs). *)
  let union (a : t) (b : t) : t =
    let push acc (lo, hi) =
      match acc with (plo, phi) :: acc' when lo <= phi + 1 -> (plo, max hi phi) :: acc' | _ -> (lo, hi) :: acc
    in
    let rec go acc a b =
      match (a, b) with
      | [], rest | rest, [] -> List.rev (List.fold_left push acc rest)
      | ((alo, _) as x) :: ra, ((blo, _) as y) :: rb -> if alo <= blo then go (push acc x) ra b else go (push acc y) a rb
    in
    if b = [] then a else if a = [] then b else go [] a b

  (* Many sets merged, pairwise in rounds: linear in their runs times the
     log of their number, where merging them one after another into one set
     would be quadratic (a set of 10,000 items, rules.md §7.8). *)
  let rec union_all (l : t list) : t =
    match l with
    | [] -> []
    | [ s ] -> s
    | _ ->
        let rec pairs = function a :: b :: rest -> union a b :: pairs rest | rest -> rest in
        union_all (pairs l)

  (* The runs of a set (§7.8). *)
  let runs (a : t) = List.length a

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

(* ── rows of bits: one bit per position ── *)

module Bits = struct
  (* 62 bits to a word: the powers of two below 2^62 are positive and leave
     different remainders mod 67, as 2 has order 66 mod 67. *)
  let width = 62

  let log2 =
    let t = Array.make 67 0 in
    for k = 0 to width - 1 do t.((1 lsl k) mod 67) <- k done;
    t

  (* The index of the lowest bit set in [w], which is not 0. *)
  let lowest w = Array.unsafe_get log2 ((w land -w) mod 67)

  (* The words of a row of [n] bits. *)
  let words n = (n + width - 1) / width

  (* Sets bit [i] of the row that starts at word [at] of [rows]. *)
  let set rows at i =
    let w = at + (i / width) in
    rows.(w) <- rows.(w) lor (1 lsl (i mod width))

  (* The bits set in [row], in ascending order. *)
  let elements (row : int array) =
    let rec count w acc = if w = 0 then acc else count (w land (w - 1)) (acc + 1) in
    let out = Array.make (Array.fold_left (fun acc w -> count w acc) 0 row) 0 in
    let k = ref 0 in
    for i = 0 to Array.length row - 1 do
      let w = ref row.(i) in
      while !w <> 0 do
        out.(!k) <- (i * width) + lowest !w;
        incr k;
        w := !w land (!w - 1)
      done
    done;
    out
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

(* Sets of positions, hashed on all their positions: [Hashtbl.hash] looks at
   the first few only, which many sets of a large pattern share. *)
module Sets = Hashtbl.Make (struct
  type t = int array

  let equal (a : t) (b : t) = a = b
  let hash (a : t) = Array.fold_left (fun h p -> (h * 31) + p) 0 a
end)

type dfa = {
  mutable states : dstate array;
      (** read without the lock: the first [count] are the states (the rest
          is room to grow); replaced by a copy twice as long when full *)
  count : int Atomic.t;
      (** set once the new state is in [states]: a domain that reads [count]
          and then [states] finds the first [count] states there *)
  index : int Sets.t;
  mutable held : int;  (** the positions in the sets of the states *)
  lock : Mutex.t;  (** taken to add a state or a transition *)
}

type auto = {
  ntags : int;
  post : int array;  (** the tags in post-order: innermost first, left to right *)
  sets : Cset.t array;
  ascii : Bytes.t array;  (** per position, 128 flags: does its set hold this ASCII character? *)
  ranges : int array array;
      (** per position, its set's runs as [lo0; hi0; lo1; hi1; …], searched
          by halves for a character outside ASCII (§9.6: logarithmic) *)
  edges : (int * events) array array;  (** per state (the positions, then the start), its edges *)
  final : events option array;  (** per state, the tags crossed after its last character *)
  next : (int * events) array array;
      (** per ASCII character and state (c × states + state), the edges that
          read it: filled when first needed *)
  preds : (int * events) array array;  (** per position, the edges into it, sorted by the position they leave *)
  words : int;  (** the words of a row of bits, one bit per position *)
  targets : int array;  (** per state, the row of its edges' targets *)
  lo : int array;  (** per state, the first word of its row not 0 *)
  hi : int array;  (** per state, the last word of its row not 0 *)
  on_ascii : int array;  (** per ASCII character, the row of the positions whose sets hold it *)
  dfa : dfa;
}

let unset : (int * events) array = [| (-1, [||]) |]

let start a = Array.length a.sets

(* ── the expansion normalized (§9.6) ──

   Loading a use takes O(N + P² + P × R) row operations (§9.6). The
   expansion has N nodes, most of them without positions (`(""*255)*255`)
   or chains of options (`p*0..255`). It is normalized first, in one pass:
   a part without positions becomes its one empty reading (two different
   ones are an ambiguity, §9.6 "at most one empty reading per node"),
   sequences and alternatives are flattened, and options and stars around
   options and stars merge. What is left has O(P + tags) nodes, every one
   with a position below it, so the first, last and after sets of every
   node, each with its positions' one tag sequence, cost O(P) per node and
   O(P²) in all. *)

type ev = int list  (** tag events crossed, in order: 2i opens tag i, 2i+1 closes it *)

type nx =
  | NNull of ev  (** a part without positions: its one empty reading *)
  | NPos of int
  | NSeq of nx list  (** two or more *)
  | NAlt of nx list  (** two or more *)
  | NOpt of nx
  | NStar of nx
  | NTag of int * nx

let mk_opt = function
  | NNull [] -> NNull []
  | NNull _ -> raise Ambiguous (* the empty text with and without the tags *)
  | (NOpt _ | NStar _) as y -> y
  | y -> NOpt y

let rec norm (x : x) : nx =
  match x with
  | XEps -> NNull []
  | XPos p -> NPos p
  | XTag (i, y) -> ( match norm y with NNull s -> NNull ((2 * i) :: (s @ [ (2 * i) + 1 ])) | y' -> NTag (i, y'))
  | XSeq parts -> (
      let rec add acc y =
        match (y, acc) with
        | NSeq l, _ -> List.fold_left add acc l
        | NNull [], _ -> acc
        | NNull s, NNull t :: rest -> NNull (t @ s) :: rest
        | _ -> y :: acc
      in
      match List.rev (List.fold_left (fun acc y -> add acc (norm y)) [] parts) with
      | [] -> NNull []
      | [ y ] -> y
      | l -> NSeq l)
  | XAlt parts -> (
      let items = List.concat_map (fun y -> match norm y with NAlt l -> l | y' -> [ y' ]) parts in
      let nulls, others = List.partition (function NNull _ -> true | _ -> false) items in
      let null =
        match nulls with
        | [] -> None
        | first :: rest -> if List.exists (fun n -> n <> first) rest then raise Ambiguous else Some first
      in
      match (others, null) with
      | [], Some n -> n
      | [], None -> NNull []
      | [ y ], None -> y
      | [ y ], Some (NNull []) -> mk_opt y
      | l, None -> NAlt l
      | l, Some n -> NAlt (n :: l))
  | XOpt y -> mk_opt (norm y)
  | XStar y -> (
      match norm y with
      | NNull [] -> NNull []
      | NNull _ -> raise Ambiguous
      | NOpt z | NStar z -> NStar z
      | z -> NStar z)

(* A node with its empty reading, and its first and last positions, each
   with its one tag sequence (from the node's start to it, from it to the
   node's end). A position is in one node's subtree only once, so the lists
   hold each position once. *)
type ann = { n : nx; null : ev option; first : (int * ev) list; last : (int * ev) list; kids : ann list }

let rec annotate (n : nx) : ann =
  match n with
  | NNull s -> { n; null = Some s; first = []; last = []; kids = [] }
  | NPos p -> { n; null = None; first = [ (p, []) ]; last = [ (p, []) ]; kids = [] }
  | NSeq parts ->
      let kids = List.map annotate parts in
      let rec firsts pre = function
        | [] -> []
        | k :: rest -> (
            let f = if pre = [] then k.first else List.map (fun (q, u) -> (q, pre @ u)) k.first in
            match k.null with Some s -> f @ firsts (pre @ s) rest | None -> f)
      in
      let rec lasts suf = function
        | [] -> []
        | k :: rest -> (
            let l = if suf = [] then k.last else List.map (fun (p, t) -> (p, t @ suf)) k.last in
            match k.null with Some s -> l @ lasts (s @ suf) rest | None -> l)
      in
      let null = List.fold_left (fun acc k -> match (acc, k.null) with Some s, Some u -> Some (s @ u) | _ -> None) (Some []) kids in
      { n; null; first = firsts [] kids; last = lasts [] (List.rev kids); kids }
  | NAlt parts ->
      let kids = List.map annotate parts in
      let null =
        List.fold_left
          (fun acc k ->
            match (acc, k.null) with
            | Some s, Some u -> if s <> u then raise Ambiguous else Some s
            | Some s, None | None, Some s -> Some s
            | None, None -> None)
          None kids
      in
      { n; null; first = List.concat_map (fun k -> k.first) kids; last = List.concat_map (fun k -> k.last) kids; kids }
  | NOpt y | NStar y ->
      let k = annotate y in
      (match k.null with Some (_ :: _) -> raise Ambiguous | _ -> ());
      { n; null = Some []; first = k.first; last = k.last; kids = [ k ] }
  | NTag (i, y) ->
      let k = annotate y in
      let o = 2 * i and cl = (2 * i) + 1 in
      {
        n;
        null = Option.map (fun s -> (o :: s) @ [ cl ]) k.null;
        first = List.map (fun (p, t) -> (p, o :: t)) k.first;
        last = List.map (fun (p, t) -> (p, t @ [ cl ])) k.last;
        kids = [ k ];
      }

(* Builds the automaton of [x] (§5.5, §9.6, the note's first part): bottom
   up each node's empty reading and first and last sets; then top down the
   set [after] of the positions that may follow each node's end, with the
   tags crossed to each and a flag for the end of the text. A position's
   edges are its [after], and it is final when the flag reaches it. Two ways
   to one target with different tags, or two empty readings of one node, are
   [Ambiguous]; the pairs of states are searched apart ([pair_search]). *)
let build (b : builder) (x : x) : auto =
  let n = b.npos in
  let root = annotate (norm x) in
  let edges = Array.make (n + 1) [] in
  let final = Array.make (n + 1) None in
  (* the union of two edge lists: a target in both is one edge only with the
     same tags (two ways with the same triple, §5.5) *)
  let mark = Array.make (max 1 n) (-1) and mark_ev = Array.make (max 1 n) [] and stamp = ref 0 in
  let union l1 l2 =
    if l2 = [] then l1
    else if l1 = [] then l2
    else begin
      incr stamp;
      List.iter (fun (q, u) -> mark.(q) <- !stamp; mark_ev.(q) <- u) l1;
      List.fold_left
        (fun acc (q, u) -> if mark.(q) = !stamp then (if mark_ev.(q) <> u then raise Ambiguous; acc) else (q, u) :: acc)
        l1 l2
    end
  in
  let prefix s l = if s = [] then l else List.map (fun (q, u) -> (q, s @ u)) l in
  let rec down (a : ann) after (flag : ev option) =
    match a.n with
    | NNull _ -> ()
    | NPos p ->
        edges.(p) <- after;
        final.(p) <- flag
    | NSeq _ ->
        ignore
          (List.fold_left
             (fun (aft, fl) k ->
               down k aft fl;
               match k.null with
               | Some s -> (union k.first (prefix s aft), Option.map (fun f -> s @ f) fl)
               | None -> (k.first, None))
             (after, flag) (List.rev a.kids))
    | NAlt _ | NOpt _ -> List.iter (fun k -> down k after flag) a.kids
    | NStar _ -> List.iter (fun k -> down k (union k.first after) flag) a.kids
    | NTag (i, _) ->
        let cl = (2 * i) + 1 in
        List.iter (fun k -> down k (prefix [ cl ] after) (Option.map (fun f -> cl :: f) flag)) a.kids
  in
  down root [] (Some []);
  edges.(n) <- root.first;
  final.(n) <- root.null;
  let follow = edges in
  let sets = Array.of_list (List.rev b.sets) in
  let ascii =
    Array.map
      (fun set ->
        let f = Bytes.make 128 '\000' in
        List.iter (fun (lo, hi) -> for c = lo to min hi 127 do Bytes.set f c '\001' done) set;
        f)
      sets
  in
  let final = Array.map (Option.map Array.of_list) final in
  let words = Bits.words n in
  let targets = Array.make ((n + 1) * words) 0 in
  Array.iteri (fun p l -> List.iter (fun (q, _) -> Bits.set targets (p * words) q) l) follow;
  let nonzero p w = targets.((p * words) + w) <> 0 in
  let rec up p w = if w < words && not (nonzero p w) then up p (w + 1) else w in
  let rec down_w p w = if w >= 0 && not (nonzero p w) then down_w p (w - 1) else w in
  let on_ascii = Array.make (128 * words) 0 in
  Array.iteri (fun q f -> Bytes.iteri (fun c b -> if b = '\001' then Bits.set on_ascii (c * words) q) f) ascii;
  {
    ntags = b.ntags;
    post = Array.of_list (List.rev b.post);
    sets;
    ascii;
    ranges = Array.map (fun set -> Array.of_list (List.concat_map (fun (lo, hi) -> [ lo; hi ]) set)) sets;
    edges = Array.map (fun l -> Array.of_list (List.rev_map (fun (q, t) -> (q, Array.of_list t)) l)) follow;
    final;
    next = Array.make ((n + 1) * 128) unset;
    preds =
      (let pr = Array.make (n + 1) [] in
       Array.iteri (fun p l -> List.iter (fun (q, t) -> pr.(q) <- (p, Array.of_list t) :: pr.(q)) l) follow;
       Array.map (fun l -> Array.of_list (List.sort (fun (p, _) (q, _) -> Int.compare p q) l)) pr);
    words;
    targets;
    lo = Array.init (n + 1) (fun p -> up p 0);
    hi = Array.init (n + 1) (fun p -> down_w p (words - 1));
    on_ascii;
    dfa = { states = [||]; count = Atomic.make 0; index = Sets.create 16; held = 0; lock = Mutex.create () };
  }

(* The pair search (§9.6, the note's third part), on rows of bits: [targets]
   holds the row T(s) of each state s (the positions 0 … n-1, then the start
   n), [words] words each; [mrows] at [moff.(x)] the row meets(x) of the
   positions whose sets meet position x's; [final] whether each state is
   final. True when two different readings of one text exist, that is when
   two different states reached on one text step into one state (two paths
   meet) or are both final.

   From each pair (p, q), started at (start, start), the new pairs are
   (x, y) for x in T(p) and y in T(q) ∧ meets(x); a pair of one state twice
   is one path so far. The rows [taken] (per state q, the x already taken
   for q) and [seen] (per position x, the y already paired with x) make each
   (x, q) row taken once and each pair found once: at most 2 (P + 1)² row
   operations. Every position reads some character and reaches a final
   state, so stopping where two paths meet is exact.

   This function is the whole search: its correctness is proved apart (the
   Lean model), and a change to the method changes only it. *)
let pair_search ~n ~words ~(targets : int array) ~(mrows : int array) ~(moff : int array) ~(final : bool array) : bool =
  let width = Bits.width in
  let taken = Array.make (max 1 ((n + 1) * words)) 0 in
  let seen = Array.make (max 1 (n * words)) 0 in
  let stack = ref (Array.make 64 0) and top = ref 0 in
  let push x y =
    if !top + 2 > Array.length !stack then stack := Array.append !stack (Array.make (Array.length !stack) 0);
    !stack.(!top) <- x;
    !stack.(!top + 1) <- y;
    top := !top + 2
  in
  let exception Found in
  try
    push n n;
    while !top > 0 do
      top := !top - 2;
      let p = !stack.(!top) and q = !stack.(!top + 1) in
      let tp = p * words and tq = q * words in
      (* two paths meet: an and of two rows *)
      if p <> q then
        for w = 0 to words - 1 do
          if targets.(tp + w) land targets.(tq + w) <> 0 then raise Found
        done;
      for w = 0 to words - 1 do
        let xs = ref (targets.(tp + w) land lnot taken.(tq + w)) in
        taken.(tq + w) <- taken.(tq + w) lor !xs;
        while !xs <> 0 do
          let x = (w * width) + Bits.lowest !xs in
          xs := !xs land (!xs - 1);
          let mx = moff.(x) and sx = x * words in
          for v = 0 to words - 1 do
            let ys = ref (targets.(tq + v) land mrows.(mx + v) land lnot seen.(sx + v)) in
            while !ys <> 0 do
              let y = (v * width) + Bits.lowest !ys in
              ys := !ys land (!ys - 1);
              seen.(sx + v) <- seen.(sx + v) lor (1 lsl (y mod width));
              let sy = (y * words) + (x / width) in
              seen.(sy) <- seen.(sy) lor (1 lsl (x mod width));
              if x <> y && final.(x) && final.(y) then raise Found;
              push x y
            done
          done
        done
      done
    done;
    false
  with Found -> true

module CsetMap = Map.Make (struct
  type t = Cset.t

  let compare = compare
end)

(* Two different readings of one text (§5.5), after [build] found none in
   the edges: the meets rows (the note's second part: the alphabet cut into
   classes at the boundaries of the sets' runs, each class with the row of
   the positions whose sets hold it, each set's row the or of its classes'),
   then [pair_search]. *)
let ambiguous (a : auto) =
  let n = Array.length a.sets in
  let words = a.words in
  let final = Array.map Option.is_some a.final in
  let ids = ref CsetMap.empty in
  let set_id =
    Array.map
      (fun set ->
        match CsetMap.find_opt set !ids with
        | Some k -> k
        | None ->
            let k = CsetMap.cardinal !ids in
            ids := CsetMap.add set k !ids;
            k)
      a.sets
  in
  let distinct = Array.make (CsetMap.cardinal !ids) [] in
  CsetMap.iter (fun set k -> distinct.(k) <- set) !ids;
  let bounds =
    Array.of_list
      (List.sort_uniq Int.compare
         (Array.fold_left (fun acc set -> List.fold_left (fun acc (lo, hi) -> lo :: (hi + 1) :: acc) acc set) [] distinct))
  in
  (* the class that starts at boundary [c] *)
  let index c =
    let rec go lo hi =
      if lo >= hi then lo
      else
        let mid = (lo + hi) / 2 in
        if bounds.(mid) < c then go (mid + 1) hi else go lo mid
    in
    go 0 (Array.length bounds - 1)
  in
  let runs = Array.map (List.map (fun (lo, hi) -> (index lo, index (hi + 1) - 1))) distinct in
  let members = Array.make (max 1 (Array.length distinct * words)) 0 in
  Array.iteri (fun x k -> Bits.set members (k * words) x) set_id;
  let or_row into i from j =
    for w = 0 to words - 1 do
      into.((i * words) + w) <- into.((i * words) + w) lor from.((j * words) + w)
    done
  in
  let each_class f = Array.iteri (fun k -> List.iter (fun (i, j) -> for c = i to j do f k c done)) runs in
  let in_class = Array.make (max 1 (Array.length bounds * words)) 0 in
  each_class (fun k c -> or_row in_class c members k);
  let meets = Array.make (max 1 (Array.length distinct * words)) 0 in
  each_class (fun k c -> or_row meets k in_class c);
  pair_search ~n ~words ~targets:a.targets ~mrows:meets ~moff:(Array.map (fun k -> k * words) set_id) ~final

(* Every text accepted is a tag, [A-Z][A-Za-z0-9_]*, and not empty (§4.3). *)
let only_tags (a : auto) =
  let n = Array.length a.sets in
  a.final.(n) = None
  && Array.for_all (fun (q, _) -> Cset.subset a.sets.(q) Cset.upper) a.edges.(n)
  && Array.for_all
       (fun i -> Array.for_all (fun (q, _) -> Cset.subset a.sets.(q) Cset.tag_chars) a.edges.(i))
       (Array.init n Fun.id)

(* ── matching (§9.2, §9.6) ── *)

(* Whether position [q]'s set holds [c]: a table for ASCII, else a search by
   halves over its runs (§9.6: logarithmic in the set's runs). *)
let mem (a : auto) q c =
  if c < 128 then Bytes.unsafe_get a.ascii.(q) c = '\001'
  else begin
    let r = Array.unsafe_get a.ranges q in
    (* the last run whose low end is at most c *)
    let lo = ref 0 and hi = ref ((Array.length r / 2) - 1) and found = ref (-1) in
    while !lo <= !hi do
      let mid = (!lo + !hi) / 2 in
      if Array.unsafe_get r (2 * mid) <= c then (found := mid; lo := mid + 1) else hi := mid - 1
    done;
    !found >= 0 && c <= Array.unsafe_get r ((2 * !found) + 1)
  end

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

(* The edges of state [p] that read [c], picked out of all its edges; for an
   ASCII [c], [filled] keeps them in [next] at [k]. *)
let reading (a : auto) p c = Array.of_list (List.filter (fun (q, _) -> mem a q c) (Array.to_list a.edges.(p)))

let filled (a : auto) k p c =
  let t = reading a p c in
  a.next.(k) <- t;
  t

(* The edges of state [p] that read [c]: small, to be inlined in the loops
   of matching. *)
let edges_on (a : auto) p c =
  if c < 128 then
    let k = (c * Array.length a.edges) + p in
    let t = Array.unsafe_get a.next k in
    if t != unset then t else filled a k p c
  else reading a p c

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
   copied when it crosses a tag; without tags, there are none to carry. The
   fallback of [run]. *)
let run_nfa (a : auto) (s : string) : int array option =
  let n = Array.length a.sets in
  let len = String.length s in
  let tags = a.ntags > 0 in
  let caps0 = if tags then Array.make (2 * a.ntags) (-1) else [||] in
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
        if tags then !nxt_c.(!nn) <- copy_apply !cur_c.(k) ev !i;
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

(* The cache of DFA states is full at 4096 states, or when their sets hold
   2^18 positions: a state is made in time linear in its set, as a step of
   the position automaton is, and pays off only when it is used again. *)
let max_dfa_states = 4096
let max_dfa_held = 1 lsl 18

(* Under the lock: the number of the DFA state of [set], made if new; -3
   when the cache is full. *)
let intern (a : auto) (set : int array) =
  let d = a.dfa in
  match Sets.find_opt d.index set with
  | Some k -> k
  | None ->
      let k = Atomic.get d.count in
      if k >= max_dfa_states || d.held + Array.length set > max_dfa_held then -3
      else begin
        let fin = ref (-1) in
        Array.iter (fun p -> if !fin < 0 && Option.is_some a.final.(p) then fin := p) set;
        let st = { set; trans = Array.make 128 (-2); tevs = Array.make 128 several; quick = Array.make 128 (-1); dfinal = !fin } in
        if k = Array.length d.states then d.states <- Array.append d.states (Array.make (max 8 k) st);
        d.states.(k) <- st;
        d.held <- d.held + Array.length set;
        Atomic.set d.count (k + 1);
        Sets.replace d.index set k;
        k
      end

(* DFA state [k], made by this domain or seen in a transition. *)
let state (a : auto) k =
  if k < Atomic.get a.dfa.count then Array.unsafe_get a.dfa.states k
  else Mutex.protect a.dfa.lock (fun () -> a.dfa.states.(k))

let start_state (a : auto) =
  if Atomic.get a.dfa.count > 0 then 0 else Mutex.protect a.dfa.lock (fun () -> intern a [| Array.length a.sets |])

(* The DFA state after [k] on [c]: -1 when none, -3 when the cache is full. *)
let rec dnext (a : auto) k c =
  let count = Atomic.get a.dfa.count in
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
        let words = a.words in
        let next = Array.make words 0 in
        Array.iter
          (fun p ->
            for w = a.lo.(p) to a.hi.(p) do
              next.(w) <- next.(w) lor a.targets.((p * words) + w)
            done)
          st.set;
        let set =
          if c < 128 then begin
            for w = 0 to words - 1 do
              next.(w) <- next.(w) land a.on_ascii.((c * words) + w)
            done;
            Bits.elements next
          end
          else Array.of_list (List.filter (fun q -> mem a q c) (Array.to_list (Bits.elements next)))
        in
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
  let count = Atomic.get a.dfa.count in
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
          let ev = Array.unsafe_get st.tevs b in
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
let nfa_into (a : auto) s caps nc = match run_nfa a s with Some c -> Array.blit c 0 caps 0 nc; true | None -> false

let matches (sc : scratch) (a : auto) (s : string) : bool =
  let len = String.length s in
  let tags = a.ntags > 0 in
  let nc = 2 * a.ntags in
  if Array.length sc.caps < nc then sc.caps <- Array.make nc (-1);
  let caps = sc.caps in
  for e = 0 to nc - 1 do Array.unsafe_set caps e (-1) done;
  let single = if tags then run_single a s caps else -4 in
  if single <> -4 then begin
    if single = -3 then nfa_into a s caps nc
    else if single < 0 then false
    else
      let fin = (state a single).dfinal in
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
  let count = Atomic.get a.dfa.count in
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
  if !cur = -3 then nfa_into a s caps nc
  else if !cur < 0 then false
  else
    let fin = (state a !cur).dfinal in
    if fin < 0 then false
    else if not tags then true
    else begin
      for e = 0 to nc - 1 do Array.unsafe_set caps e (-1) done;
      (match a.final.(fin) with
      | Some ev -> for e = 0 to Array.length ev - 1 do caps.(ev.(e)) <- len done
      | None -> ());
      let q = ref fin in
      let words = a.words in
      for step = !k - 1 downto 0 do
        let ps = Array.unsafe_get a.preds !q in
        let j = ref 0 in
        if Array.length ps > 1 then begin
          (* The one position of the state read before with an edge into q
             (§5.5): the first whose row of targets has q's bit; then that
             edge among q's predecessors, which are sorted by position. *)
          let set = (state a (Array.unsafe_get sts step)).set in
          let w = !q / Bits.width and bit = 1 lsl (!q mod Bits.width) in
          let i = ref 0 in
          while Array.unsafe_get a.targets ((Array.unsafe_get set !i * words) + w) land bit = 0 do incr i done;
          let p = Array.unsafe_get set !i in
          let lo = ref 0 and hi = ref (Array.length ps - 1) in
          while !lo < !hi do
            let mid = (!lo + !hi) / 2 in
            if fst (Array.unsafe_get ps mid) < p then lo := mid + 1 else hi := mid
          done;
          j := !lo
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
