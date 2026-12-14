(* Tables for keys read from untrusted input (names of a schema file, type
   ids, a package's names): a balanced tree ordered by [compare], O(log n)
   per operation whatever the keys (spec §7, "Work"). OCaml's [Hashtbl]
   hashes strings with a function that has collisions whatever its seed, so
   crafted names would make it quadratic. The schema checker, the rule
   loader and the package layer use this module under the name [Hashtbl];
   it has the part of [Hashtbl]'s interface they use. Keys are compared
   structurally: strings, numbers and tuples or lists of them. *)

type ('k, 'v) tree = E | N of ('k, 'v) tree * 'k * 'v * ('k, 'v) tree * int

let height = function E -> 0 | N (_, _, _, _, h) -> h
let node l k v r = N (l, k, v, r, 1 + max (height l) (height r))

let balance l k v r =
  let hl = height l and hr = height r in
  if hl > hr + 1 then
    match l with
    | N (ll, lk, lv, lr, _) when height ll >= height lr -> node ll lk lv (node lr k v r)
    | N (ll, lk, lv, N (lrl, lrk, lrv, lrr, _), _) -> node (node ll lk lv lrl) lrk lrv (node lrr k v r)
    | _ -> node l k v r
  else if hr > hl + 1 then
    match r with
    | N (rl, rk, rv, rr, _) when height rr >= height rl -> node (node l k v rl) rk rv rr
    | N (N (rll, rlk, rlv, rlr, _), rk, rv, rr, _) -> node (node l k v rll) rlk rlv (node rlr rk rv rr)
    | _ -> node l k v r
  else node l k v r

let rec add k v = function
  | E -> N (E, k, v, E, 1)
  | N (l, k', v', r, h) ->
      let c = compare k k' in
      if c = 0 then N (l, k, v, r, h) else if c < 0 then balance (add k v l) k' v' r else balance l k' v' (add k v r)

let rec find k = function
  | E -> None
  | N (l, k', v, r, _) ->
      let c = compare k k' in
      if c = 0 then Some v else if c < 0 then find k l else find k r

let rec fold_tree f t acc = match t with E -> acc | N (l, k, v, r, _) -> fold_tree f r (f k v (fold_tree f l acc))

type ('k, 'v) t = { mutable tree : ('k, 'v) tree; mutable size : int }

let create (_ : int) : ('k, 'v) t = { tree = E; size = 0 }
let find_opt t k = find k t.tree
let mem t k = match find k t.tree with Some _ -> true | None -> false

let replace t k v =
  if not (mem t k) then t.size <- t.size + 1;
  t.tree <- add k v t.tree

let length t = t.size
let fold f t acc = fold_tree f t.tree acc
let iter f t = fold (fun k v () -> f k v) t ()
