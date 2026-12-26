(* Patterns as position automata (rules.md §5.5, §9.6): character sets, the
   expansion of a pattern, its automaton on rows of bits, the check that no
   text has two readings with the pattern's width, and the one-pass matcher. *)

(* ── character sets: sorted, disjoint, non-adjacent ranges of code points ── *)

module Cset = struct
  type t = (int * int) list

  let range a b : t = [ (a, b) ]
  let single c : t = [ (c, c) ]

  (* The union of ranges in any order, as maximal runs. *)
  let of_ranges (l : t) : t =
    List.sort (fun (a, _) (b, _) -> Int.compare a b) l
    |> List.fold_left
         (fun acc (lo, hi) ->
           match acc with (plo, phi) :: rest when lo <= phi + 1 -> (plo, max hi phi) :: rest | _ -> (lo, hi) :: acc)
         []
    |> List.rev

  (* Whether every code point of [a] is one of [b], which has few ranges. *)
  let within (a : t) (b : t) = List.for_all (fun (lo, hi) -> List.exists (fun (blo, bhi) -> blo <= lo && hi <= bhi) b) a

  let digit = range 48 57
  let upper = range 65 90
  let lower = range 97 122
  let alpha = upper @ lower
  let alnum = digit @ alpha
  let in_tags = of_ranges ((95, 95) :: alnum)
end

(* ── tags ── *)

(* The bits of an integer that a set of numbers uses. *)
let word_bits = 62

(* The most tags (captures, and uses of named patterns with conditions) that
   are told apart. Each is an operation of the clause that uses the pattern,
   so a clause that loads has fewer ([Rule_load] checks that at its limit). *)
let max_tags = 2 * word_bits

(* Sets of tags, a bit for each number. *)
module Tags = struct
  type t = { low : int; high : int }

  let none = { low = 0; high = 0 }
  let is_none s = s.low = 0 && s.high = 0

  (* The set of the tag [n], or empty from [max_tags] on. *)
  let one n =
    if n < word_bits then { low = 1 lsl n; high = 0 }
    else if n < max_tags then { low = 0; high = 1 lsl (n - word_bits) }
    else none

  let union a b = { low = a.low lor b.low; high = a.high lor b.high }
  let inter a b = { low = a.low land b.low; high = a.high land b.high }
  let compare a b = match Int.compare a.low b.low with 0 -> Int.compare a.high b.high | c -> c

  (* The tags with [n] added to their numbers. [max_int] is the bits of a word. *)
  let shift n s =
    if n < word_bits then
      { low = (s.low lsl n) land max_int; high = ((s.high lsl n) land max_int) lor (s.low lsr (word_bits - n)) }
    else if n < max_tags then { low = 0; high = (s.low lsl (n - word_bits)) land max_int }
    else none
end

(* The tags opened and closed at one place of a text. *)
type events = { opened : Tags.t; closed : Tags.t }

let no_events = { opened = Tags.none; closed = Tags.none }
let both a b = { opened = Tags.union a.opened b.opened; closed = Tags.union a.closed b.closed }
let only ~wanted e = { opened = Tags.inter e.opened wanted.opened; closed = Tags.inter e.closed wanted.closed }
let is_nothing e = Tags.is_none e.opened && Tags.is_none e.closed
let shift n e = if n = 0 then e else { opened = Tags.shift n e.opened; closed = Tags.shift n e.closed }

(* ── the expansion (§5.5) ── *)

(* An expansion, its parts shared where they are copies: a named pattern
   stands in each use as it was made where it is defined, and a count
   repeats one part. Positions and tags are numbered only when the automaton
   is built, so nothing here depends on the length of the expansion. ['tag]
   is what a tag is for. *)
type 'tag expansion = {
  part : 'tag part;
  positions : int;
  tags : int;
  empty : events option;  (** its empty reading, the tags numbered from its first *)
  crosses : bool;  (** the empty reading crosses tags, also ones past [max_tags] *)
  ambiguous : bool;  (** some part has two empty readings (§9.6, "At most one empty reading per node") *)
}

and 'tag part =
  | Empty
  | Position of Cset.t
  | Seq of 'tag expansion * 'tag expansion
  | Alt of 'tag expansion * 'tag expansion
  | Opt of 'tag expansion
  | Star of 'tag expansion
  | Capture of 'tag * 'tag expansion
      (** the number of a capture or use comes after those inside it, as it
          is checked after them (§9.2) *)
  | Use of 'tag * 'tag expansion  (** a named pattern with conditions, which see its captures *)
  | Closed of 'tag expansion  (** one without: nothing sees its captures *)

let nothing = { part = Empty; positions = 0; tags = 0; empty = Some no_events; crosses = false; ambiguous = false }
let position set = { nothing with part = Position set; positions = 1; empty = None }

let seq a b =
  match (a.part, b.part) with
  | Empty, _ -> b
  | _, Empty -> a
  | _ ->
      let empty = match (a.empty, b.empty) with Some e, Some f -> Some (both e (shift a.tags f)) | _ -> None in
      {
        part = Seq (a, b);
        positions = a.positions + b.positions;
        tags = a.tags + b.tags;
        empty;
        crosses = empty <> None && (a.crosses || b.crosses);
        ambiguous = a.ambiguous || b.ambiguous;
      }

(* An empty reading that crosses tags is another than the option's own. *)
let opt a =
  match a.empty with
  | Some _ -> if a.crosses then { a with ambiguous = true } else a
  | None -> { a with part = Opt a; empty = Some no_events }

(* The parts of an alternative cross different tags, so two empty readings
   are one only when neither crosses any. *)
let alt a b =
  match (a.part, b.part) with
  | Empty, _ -> opt b
  | _, Empty -> opt a
  | _ ->
      let crosses = a.crosses || b.crosses in
      let twice = a.empty <> None && b.empty <> None && crosses in
      let empty = if a.empty <> None then a.empty else Option.map (shift a.tags) b.empty in
      {
        part = Alt (a, b);
        positions = a.positions + b.positions;
        tags = a.tags + b.tags;
        empty;
        crosses;
        ambiguous = a.ambiguous || b.ambiguous || twice;
      }

(* No tag stands in a repetition (§5.4). *)
let star a = match a.part with Empty | Star _ -> a | _ -> { a with part = Star a; empty = Some no_events }

let tag part a =
  let own = Tags.one a.tags in
  let empty = Option.map (both { opened = own; closed = own }) a.empty in
  { a with part; tags = a.tags + 1; empty; crosses = empty <> None }

let capture t a = tag (Capture (t, a)) a
let use t a = tag (Use (t, a)) a
let closed a = if a.tags = 0 then a else { a with part = Closed a }

(* p*n..m (m = n for p*n), and p*n.. without m. *)
let count p n m =
  match p.part with
  | Empty -> nothing (* whatever the count *)
  | _ -> (
      let rec copies acc k = if k = 0 then acc else copies (seq acc p) (k - 1) in
      let rec options acc k = if k = 0 then acc else options (opt (seq p acc)) (k - 1) in
      let first = copies nothing n in
      match m with None -> seq first (star p) | Some m -> seq first (options nothing (m - n)))

(* ── rows of bits, 62 to a word ── *)

let words n = (n + word_bits - 1) / word_bits
let set_bit row at i = row.(at + (i / word_bits)) <- row.(at + (i / word_bits)) lor (1 lsl (i mod word_bits))
let has_bit row at i = row.(at + (i / word_bits)) land (1 lsl (i mod word_bits)) <> 0

(* The place of the one bit of a word: the powers of two are different
   modulo 67. *)
let place_of =
  let t = Array.make 67 0 in
  for i = 0 to word_bits - 1 do t.((1 lsl i) mod 67) <- i done;
  t

let rec each_bit base f word =
  if word <> 0 then begin
    let low = word land -word in
    f (base + Array.get place_of (low mod 67));
    each_bit base f (word lxor low)
  end

let iter_row f row at n = for w = 0 to n - 1 do each_bit (w * word_bits) f row.(at + w) done

(* ── the automaton ── *)

(* State 0 is the start, state i + 1 the position i, which reads one
   character of its set. *)
type 'tag auto = {
  states : int;
  width : int;  (** words in a row *)
  targets : int array;  (** a row for each state: the states after it *)
  final : bool array;
  sets : Cset.t array;  (** by position *)
  bounds : int array;
      (** the code points where a class of characters starts, from 0: they are
          cut at the ends of the sets' runs *)
  reads : int array;  (** a row for each class: the states that read it *)
  layout : 'tag layout;
}

(* The parts of an expansion laid out, each before those inside it, with the
   numbers of its first position and first tag. *)
and 'tag layout = {
  nodes : 'tag node array;
  tag_of : ('tag * int option) array;
      (** the first [max_tags] tags, with the use whose own capture it is:
          [None] if nothing sees it, -1 for one of the pattern itself *)
}

and 'tag node = { x : 'tag expansion; at : int; first_tag : int; mutable left : int; mutable right : int }

let lay_out ~step x =
  let nodes = ref [] and count = ref 0 and tags = ref [] in
  let rec go = function
    | [] -> ()
    | (x, at, first_tag, owner, link) :: rest ->
        step 1;
        let n = !count in
        incr count;
        let node = { x; at; first_tag; left = -1; right = -1 } in
        nodes := node :: !nodes;
        link n;
        let left y owner = (y, at, first_tag, owner, fun i -> node.left <- i) in
        let rest =
          match x.part with
          | Empty | Position _ -> rest
          | Seq (a, b) | Alt (a, b) ->
              left a owner :: (b, at + a.positions, first_tag + a.tags, owner, fun i -> node.right <- i) :: rest
          | Opt a | Star a -> left a owner :: rest
          | Closed a -> left a None :: rest
          | Capture (t, a) ->
              tags := (first_tag + a.tags, (t, owner)) :: !tags;
              left a owner :: rest
          | Use (t, a) ->
              let own = first_tag + a.tags in
              tags := (own, (t, owner)) :: !tags;
              left a (Some own) :: rest
        in
        go rest
  in
  go [ (x, 0, 0, Some (-1), ignore) ];
  let tags = List.sort (fun (a, _) (b, _) -> Int.compare a b) (List.filter (fun (n, _) -> n < max_tags) !tags) in
  { nodes = Array.of_list (List.rev !nodes); tag_of = Array.of_list (List.map snd tags) }

(* The states after each state (§9.6's note, the first part): from the last
   part to the first, the row of the first positions of each; then the other
   way the row of the positions that may follow its end, and whether the text
   may end there. A row that is another's is shared. *)
let link nodes ~states ~width =
  let n = Array.length nodes in
  let targets = Array.make (states * width) 0 and final = Array.make states false in
  let none = [||] in
  let join p q =
    if p == none then q else if q == none then p else Array.init width (fun w -> Array.get p w lor Array.get q w)
  in
  let accepts_empty i = nodes.(i).x.empty <> None in
  let first = Array.make n none in
  for i = n - 1 downto 0 do
    let x = nodes.(i) in
    first.(i) <-
      (match x.x.part with
      | Empty -> none
      | Position _ ->
          let row = Array.make width 0 in
          set_bit row 0 (x.at + 1);
          row
      | Seq _ -> if accepts_empty x.left then join first.(x.left) first.(x.right) else first.(x.left)
      | Alt _ -> join first.(x.left) first.(x.right)
      | Opt _ | Star _ | Capture _ | Use _ | Closed _ -> first.(x.left))
  done;
  let after = Array.make n none and ends = Array.make n false in
  ends.(0) <- true;
  let put state row = if row != none then Array.blit row 0 targets (state * width) width in
  for i = 0 to n - 1 do
    let x = nodes.(i) in
    let give j row e =
      after.(j) <- row;
      ends.(j) <- e
    in
    match x.x.part with
    | Empty -> ()
    | Position _ ->
        put (x.at + 1) after.(i);
        final.(x.at + 1) <- ends.(i)
    | Seq _ ->
        give x.right after.(i) ends.(i);
        if accepts_empty x.right then give x.left (join first.(x.right) after.(i)) ends.(i) else give x.left first.(x.right) false
    | Alt _ -> give x.left after.(i) ends.(i); give x.right after.(i) ends.(i)
    | Star _ -> give x.left (join first.(x.left) after.(i)) ends.(i)
    | Opt _ | Capture _ | Use _ | Closed _ -> give x.left after.(i) ends.(i)
  done;
  put 0 first.(0);
  final.(0) <- accepts_empty 0;
  (targets, final)

(* The last of [bounds] that is at most [c]. *)
let class_in (bounds : int array) c =
  let rec go lo hi = if hi - lo <= 1 then lo else let mid = (lo + hi) / 2 in if bounds.(mid) <= c then go mid hi else go lo mid in
  go 0 (Array.length bounds)

let each_class bounds f (set : Cset.t) =
  List.iter
    (fun (lo, hi) ->
      let rec go k = if k < Array.length bounds && bounds.(k) <= hi then (f k; go (k + 1)) in
      go (class_in bounds lo))
    set

(* The automaton of an expansion whose cost is paid. *)
let build ~step layout =
  let nodes = layout.nodes in
  step (2 * Array.length nodes);
  let x = nodes.(0).x in
  let states = x.positions + 1 in
  let width = words states in
  let targets, final = link nodes ~states ~width in
  let sets = Array.make x.positions [] in
  Array.iter (fun n -> match n.x.part with Position s -> sets.(n.at) <- s | _ -> ()) nodes;
  let bounds =
    Array.fold_left (fun acc s -> List.fold_left (fun acc (lo, hi) -> lo :: (hi + 1) :: acc) acc s) [ 0 ] sets
    |> List.sort_uniq Int.compare |> Array.of_list
  in
  let reads = Array.make (Array.length bounds * width) 0 in
  Array.iteri (fun i s -> step 1; each_class bounds (fun k -> step 1; set_bit reads (k * width) (i + 1)) s) sets;
  { states; width; targets; final; sets; bounds; reads; layout }

(* ── ambiguity and width (§5.5, §7.5) ── *)

(* For each state, the row of the positions whose sets meet its own (§9.6's
   note, the second part): one row for each set that is written. *)
let meets ~step a =
  let rows = ref [] in
  Array.init a.states (fun s ->
      if s = 0 then [||]
      else
        let set = a.sets.(s - 1) in
        match List.assq_opt set !rows with
        | Some row -> row
        | None ->
            let row = Array.make a.width 0 in
            each_class a.bounds (fun k -> step 1; for w = 0 to a.width - 1 do row.(w) <- row.(w) lor a.reads.((k * a.width) + w) done) set;
            rows := (set, row) :: !rows;
            row)

(* The words of each row between its first and last that aren't zero. *)
let spans rows ~count ~width =
  Array.init count (fun r ->
      let at = r * width in
      let last = ref width in
      while !last > 0 && rows.(at + !last - 1) = 0 do decr last done;
      let first = ref 0 in
      while !first < !last && rows.(at + !first) = 0 do incr first done;
      (!first, !last))

exception Two_readings

(* The pair search of §9.6's note, the third part. From each pair (p, q) of
   states that one text reaches, started at (start, start), the new pairs are
   (x, y) for x in T(p) and y in T(q) whose sets meet; the pairs found from
   (p, q) through x don't depend on p, so [taken] (by q, the x looked at) and
   [seen] (by x, the y found) make each (x, q) row looked at once and each
   pair found once. A row operation looks only at the words between the
   first and last of T(p) or T(q) that aren't zero. Raises [Two_readings]
   when two paths meet, or both may end; else gives [seen]. *)
let pair_search ~step a =
  let { states; width; targets; final; _ } = a in
  let meets = meets ~step a in
  let span = spans targets ~count:states ~width in
  let taken = Array.make (states * width) 0 and seen = Array.make (states * width) 0 in
  let todo = Stack.create () in
  Stack.push 0 todo;
  while not (Stack.is_empty todo) do
    let pair = Stack.pop todo in
    let p = pair / states and q = pair mod states in
    let p_from, p_to = span.(p) and q_from, q_to = span.(q) in
    let tp = p * width and tq = q * width in
    if p <> q then
      for w = max p_from q_from to min p_to q_to - 1 do
        if Array.get targets (tp + w) land Array.get targets (tq + w) <> 0 then raise Two_readings
      done;
    let rows = ref 1 in
    for w = p_from to p_to - 1 do
      let fresh = targets.(tp + w) land lnot taken.(tq + w) in
      if fresh <> 0 then begin
        taken.(tq + w) <- taken.(tq + w) lor fresh;
        each_bit (w * word_bits)
          (fun x ->
            incr rows;
            let m = meets.(x) and sx = x * width in
            for v = q_from to q_to - 1 do
              let ys = Array.get targets (tq + v) land Array.get m v land lnot (Array.get seen (sx + v)) in
              if ys <> 0 then
                each_bit (v * word_bits)
                  (fun y ->
                    set_bit seen sx y;
                    set_bit seen (y * width) x;
                    if x <> y && final.(x) && final.(y) then raise Two_readings;
                    Stack.push ((x * states) + y) todo)
                  ys
            done)
          fresh
      end
    done;
    step !rows
  done;
  seen

let popcount =
  let rec go n x = if x = 0 then n else go (n + 1) (x land (x - 1)) in
  go 0

(* The degeneracy of the graph with a row of neighbours for each state: take
   away, again and again, one with the fewest neighbours left; the largest
   number any had then. *)
let degeneracy ~step rows ~states ~width =
  let degree =
    Array.init states (fun v ->
        let n = ref (if has_bit rows (v * width) v then -1 else 0) in
        for w = 0 to width - 1 do n := !n + popcount rows.((v * width) + w) done;
        !n)
  in
  step (Array.fold_left ( + ) states degree);
  let by_degree = Array.make (states + 1) [] in
  let put v = by_degree.(degree.(v)) <- v :: by_degree.(degree.(v)) in
  for v = 0 to states - 1 do put v done;
  let gone = Array.make states false in
  let rec go d most =
    if d > states then most
    else
      match by_degree.(d) with
      | [] -> go (d + 1) most
      | v :: rest ->
          by_degree.(d) <- rest;
          if gone.(v) || degree.(v) <> d then go d most
          else begin
            gone.(v) <- true;
            iter_row (fun w -> if not gone.(w) then (degree.(w) <- degree.(w) - 1; put w)) rows (v * width) width;
            go (max 0 (d - 1)) (max most d)
          end
  in
  go 0 0

(* The width of a pattern (§7.5), or [None] if some text has two readings. *)
let width_of ~step a =
  if a.layout.nodes.(0).x.ambiguous then None
  else if a.states = 1 then Some 1
  else match pair_search ~step a with seen -> Some (degeneracy ~step seen ~states:a.states ~width:a.width + 1) | exception Two_readings -> None

(* Whether the pattern accepts tags only (§4.3): not the empty text, a first
   character of [A-Z], then [A-Za-z0-9_]. *)
let only_tags a =
  (not a.final.(0))
  && Array.for_all (fun s -> Cset.within s Cset.in_tags) a.sets
  &&
  let ok = ref true in
  iter_row (fun s -> if not (Cset.within a.sets.(s - 1) Cset.upper) then ok := false) a.targets 0 a.width;
  !ok

(* ── the tags crossed ── *)

(* By state and state after it, the tags crossed between them; by state, those
   crossed after it at the end of the text. No tag stands in a repetition, so
   they are the same however the one leads to the other (§9.6). *)
type crossed = { events : events array; between : Bytes.t  (** 32 bits: an index of [events] *); at_end : int array }

let between c a p q = Int32.to_int (Bytes.get_int32_ne c.between (4 * ((p * a.states) + q)))

module Events = Map.Make (struct
  type t = events

  let compare a b = match Tags.compare a.opened b.opened with 0 -> Tags.compare a.closed b.closed | c -> c
end)

(* As [link], with lists of the states and the tags on the way to them. Only
   the tags of [wanted] count. *)
let cross a ~wanted =
  let numbers = ref (Events.singleton no_events 0) and list = ref [ no_events ] in
  let number e =
    let e = only ~wanted e in
    match Events.find_opt e !numbers with
    | Some n -> n
    | None ->
        let n = Events.cardinal !numbers in
        numbers := Events.add e n !numbers;
        list := e :: !list;
        n
  in
  let nodes = a.layout.nodes in
  let n = Array.length nodes in
  let behind e l = if is_nothing (only ~wanted e) then l else List.map (fun (s, f) -> (s, both e f)) l in
  let stamp = Array.make a.states 0 and round = ref 0 in
  (* a star leads back into itself: a state is in both lists with the same tags *)
  let join p q =
    match (p, q) with
    | [], l | l, [] -> l
    | _ ->
        incr round;
        List.iter (fun (s, _) -> stamp.(s) <- !round) p;
        List.rev_append (List.rev p) (List.filter (fun (s, _) -> stamp.(s) <> !round) q)
  in
  let empty_of i = match nodes.(i).x.empty with Some e -> Some (shift nodes.(i).first_tag e) | None -> None in
  let own i = Tags.one (nodes.(i).first_tag + nodes.(i).x.tags - 1) in
  let first = Array.make n [] in
  for i = n - 1 downto 0 do
    let x = nodes.(i) in
    first.(i) <-
      (match x.x.part with
      | Empty -> []
      | Position _ -> [ (x.at + 1, no_events) ]
      | Seq _ -> ( match empty_of x.left with Some e -> join first.(x.left) (behind e first.(x.right)) | None -> first.(x.left))
      | Alt _ -> join first.(x.left) first.(x.right)
      | Opt _ | Star _ | Closed _ -> first.(x.left)
      | Capture _ | Use _ -> behind { no_events with opened = own i } first.(x.left))
  done;
  let between = Bytes.make (4 * a.states * a.states) '\000' and at_end = Array.make a.states 0 in
  let put p l = List.iter (fun (q, e) -> Bytes.set_int32_ne between (4 * ((p * a.states) + q)) (Int32.of_int (number e))) l in
  let after = Array.make n [] and ends = Array.make n None in
  ends.(0) <- Some no_events;
  for i = 0 to n - 1 do
    let x = nodes.(i) in
    let give j l e =
      after.(j) <- l;
      ends.(j) <- e
    in
    match x.x.part with
    | Empty -> ()
    | Position _ ->
        put (x.at + 1) after.(i);
        at_end.(x.at + 1) <- Option.fold ~none:0 ~some:number ends.(i)
    | Seq _ -> (
        give x.right after.(i) ends.(i);
        match empty_of x.right with
        | Some e -> give x.left (join first.(x.right) (behind e after.(i))) (Option.map (both e) ends.(i))
        | None -> give x.left first.(x.right) None)
    | Alt _ -> give x.left after.(i) ends.(i); give x.right after.(i) ends.(i)
    | Star _ -> give x.left (join first.(x.left) after.(i)) ends.(i)
    | Opt _ | Closed _ -> give x.left after.(i) ends.(i)
    | Capture _ | Use _ ->
        let e = { no_events with closed = own i } in
        give x.left (behind e after.(i)) (Option.map (both e) ends.(i))
  done;
  put 0 first.(0);
  (match empty_of 0 with Some e -> at_end.(0) <- number e | None -> ());
  { events = Array.of_list (List.rev !list); between; at_end }

(* ── the DFA ── *)

(* What a step to the next set of live states does: for each of its states
   the one of the set before that leads to it, and the tags crossed. *)
type move = { from : int array; crossing : events array }

(* Every path goes on, and crosses no tag. *)
let stay = { from = [||]; crossing = [||] }

(* The sets of live states, numbered, 0 the start; made when the schema is
   loaded if they fit a bound that the pattern's cost gives. *)
type dfa = {
  classes : int;
  ascii : int array;  (** the class of each ASCII character *)
  next : int array;  (** by set and class: the next set times [classes], or -1 *)
  moves : move array;  (** the same, empty without tags *)
  accepts : int array;  (** by set: the place in it of the state that may end the text, or -1 *)
  end_events : events array;
  single : bool;  (** every set is of one state *)
}

type 'tag matcher = { auto : 'tag auto; tagged : crossed option; dfa : dfa option }

module Rows = Map.Make (struct
  type t = int array

  let compare (a : t) (b : t) =
    let rec go i = if i >= Array.length a then 0 else match Int.compare a.(i) b.(i) with 0 -> go (i + 1) | c -> c in
    go 0
end)

let max_dfa_entries = 1 lsl 16

let make_dfa a tagged ~cost =
  let classes = Array.length a.bounds in
  let most = min cost max_dfa_entries in
  let width = a.width in
  let numbers = ref Rows.empty and count = ref 0 and todo = Queue.create () in
  let add row =
    match Rows.find_opt row !numbers with
    | Some n -> n
    | None ->
        let n = !count in
        incr count;
        numbers := Rows.add row n !numbers;
        let set = ref [] in
        iter_row (fun s -> set := s :: !set) row 0 width;
        Queue.add (Array.of_list (List.rev !set)) todo;
        n
  in
  let start = Array.make width 0 in
  set_bit start 0 0;
  ignore (add start);
  let next = ref [] and moves = ref [] and accepts = ref [] and end_events = ref [] in
  let work = ref 0 and single = ref true in
  let no_move = { from = [||]; crossing = [||] } in
  let step set c k =
    work := !work + (Array.length set * width);
    let reads = k * width in
    let row = Array.make width 0 in
    Array.iter (fun p -> for w = 0 to width - 1 do row.(w) <- row.(w) lor (a.targets.((p * width) + w) land a.reads.(reads + w)) done) set;
    if Array.for_all (fun w -> w = 0) row then begin
      next := -1 :: !next;
      if c <> None then moves := no_move :: !moves
    end
    else begin
      next := (add row * classes) :: !next;
      match c with
      | None -> ()
      | Some c ->
          let from = ref [] in
          iter_row
            (fun q ->
              let rec source i = if has_bit a.targets (set.(i) * width) q then i else source (i + 1) in
              let i = source 0 in
              from := (i, c.events.(between c a set.(i) q)) :: !from)
            row 0 width;
          let l = Array.of_list (List.rev !from) in
          let same = ref (Array.length l = Array.length set) in
          Array.iteri (fun j (i, e) -> if i <> j || e != no_events then same := false) l;
          moves := (if !same then stay else { from = Array.map fst l; crossing = Array.map snd l }) :: !moves
    end
  in
  let rec go () =
    match Queue.take_opt todo with
    | None -> true
    | Some _ when !count * classes > most || !work > 4 * cost -> false
    | Some set ->
        if Array.length set > 1 then single := false;
        let accept = ref (-1) in
        Array.iteri (fun i p -> if a.final.(p) then accept := i) set;
        accepts := !accept :: !accepts;
        end_events :=
          (match tagged with Some c when !accept >= 0 -> c.events.(c.at_end.(set.(!accept))) | _ -> no_events) :: !end_events;
        for k = 0 to classes - 1 do step set tagged k done;
        go ()
  in
  if classes > most || not (go ()) then None
  else
    let arr l = Array.of_list (List.rev l) in
    Some
      {
        classes;
        ascii = Array.init 128 (class_in a.bounds);
        next = arr !next;
        moves = arr !moves;
        accepts = arr !accepts;
        end_events = arr !end_events;
        single = !single;
      }

(* What matches a pattern whose cost is [cost]: only the tags of [wanted] are
   noted. *)
let matcher auto ~wanted ~cost =
  let tagged = if is_nothing wanted then None else Some (cross auto ~wanted) in
  { auto; tagged; dfa = make_dfa auto tagged ~cost }

(* ── matching (§9.2) ── *)

(* Where the tags of the one reading open and close: the byte, and how many
   characters are before it; -1 for a tag that took no part. *)
type marks = int array  (** four for each tag *)

let new_marks n : marks = Array.make (4 * n) (-1)
let open_byte (m : marks) tag = m.(4 * tag)
let open_char (m : marks) tag = m.((4 * tag) + 1)
let close_byte (m : marks) tag = m.((4 * tag) + 2)
let close_char (m : marks) tag = m.((4 * tag) + 3)

let note (marks : marks) e ~byte ~char =
  (* [at]: the first of the two places of the tag whose bit is the lowest *)
  let rec put mask at =
    if mask <> 0 then begin
      if mask land 1 = 1 then begin
        marks.(at) <- byte;
        marks.(at + 1) <- char
      end;
      put (mask lsr 1) (at + 4)
    end
  in
  put e.opened.low 0;
  put e.opened.high (4 * word_bits);
  put e.closed.low 2;
  put e.closed.high ((4 * word_bits) + 2)

(* The places where a path crossed tags, the last first: paths share what
   they have in common, and those of a path that ends are let go. *)
type trail = (events * int * int) list

let note_trail marks (trail : trail) = List.iter (fun (e, byte, char) -> note marks e ~byte ~char) trail

let accepts (a : _ auto) d s =
  let n = String.length s in
  let rec go set i =
    if i >= n then d.accepts.(set / d.classes) >= 0
    else
      let b = Char.code (String.get s i) in
      if b < 128 then
        let set = Array.get d.next (set + Array.get d.ascii b) in
        set >= 0 && go set (i + 1)
      else
        let set = d.next.(set + class_in a.bounds (Utf8.decode s i)) in
        set >= 0 && go set (i + Utf8.length_of_lead b)
  in
  go 0 0

let class_at (a : _ auto) d s i =
  let b = Char.code (String.get s i) in
  if b < 128 then Array.get d.ascii b else class_in a.bounds (Utf8.decode s i)

(* One path only: it is the reading. *)
let run_single a d s marks =
  let n = String.length s in
  let rec go set i char =
    if i >= n then begin
      let set = set / d.classes in
      d.accepts.(set) >= 0
      && begin
           note marks d.end_events.(set) ~byte:i ~char;
           true
         end
    end
    else begin
      let at = set + class_at a d s i in
      let set = Array.get d.next at in
      set >= 0
      && begin
           let move = Array.get d.moves at in
           if move != stay then note marks move.crossing.(0) ~byte:i ~char;
           go set (i + Utf8.length_of_lead (Char.code (String.get s i))) (char + 1)
         end
    end
  in
  go 0 0 0

(* A trail for each live state. *)
let run_sets a d s marks =
  let n = String.length s in
  let rec go set (trails : trail array) i char =
    if i >= n then begin
      let set = set / d.classes in
      let last = d.accepts.(set) in
      last >= 0
      && begin
           note marks d.end_events.(set) ~byte:i ~char;
           note_trail marks trails.(last);
           true
         end
    end
    else begin
      let at = set + class_at a d s i in
      let set = d.next.(at) in
      set >= 0
      && begin
           let move = Array.get d.moves at in
           let { from; crossing } = move in
           let trails =
             if move == stay then trails
             else Array.mapi
               (fun j k ->
                 let e = crossing.(j) in
                 if e == no_events then trails.(k) else (e, i, char) :: trails.(k))
               from
           in
           go set trails (i + Utf8.length_of_lead (Char.code s.[i])) (char + 1)
         end
    end
  in
  go 0 [| [] |] 0 0

(* Without a DFA, on the rows: one path for each live state, at most as many
   as the pattern is wide. *)
let run_rows a tagged s marks =
  let n = String.length s in
  let rec go (live : (int * trail) list) i char =
    if i >= n then
      match List.find_opt (fun (p, _) -> a.final.(p)) live with
      | None -> false
      | Some (p, trail) ->
          Option.iter (fun c -> note marks c.events.(c.at_end.(p)) ~byte:i ~char) tagged;
          note_trail marks trail;
          true
    else begin
      let reads = class_in a.bounds (Utf8.decode s i) * a.width in
      let next = ref [] in
      List.iter
        (fun (p, trail) ->
          let at = p * a.width in
          for w = 0 to a.width - 1 do
            each_bit (w * word_bits)
              (fun q ->
                let trail =
                  match tagged with
                  | None -> trail
                  | Some c -> ( match between c a p q with 0 -> trail | e -> (c.events.(e), i, char) :: trail)
                in
                next := (q, trail) :: !next)
              (Array.get a.targets (at + w) land Array.get a.reads (reads + w))
          done)
        live;
      !next <> [] && go !next (i + Utf8.length_of_lead (Char.code s.[i])) (char + 1)
    end
  in
  go [ (0, []) ] 0 0

(* Whether the pattern accepts the text, with the places of its reading's
   tags in [marks]. *)
let run m s marks =
  match (m.dfa, m.tagged) with
  | None, _ -> run_rows m.auto m.tagged s marks
  | Some d, None -> accepts m.auto d s
  | Some d, Some _ -> if d.single then run_single m.auto d s marks else run_sets m.auto d s marks
