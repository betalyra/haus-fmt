(* The keys and tags of a schema, each once: a name is compared as text where
   it is written and where a key or tag of the data is looked up, and by its
   number everywhere else, so that a long name that spreads copy many times
   costs its length once (spec §14, "The work of loading"). The table is
   ordered, as a hashed one can be made slow by chosen names. *)

module Texts = Map.Make (String)

type name = { text : string; number : int }
type t = { mutable by_text : name Texts.t; mutable count : int }

(* Whether two names are the same: mostly their lengths tell. *)
let[@inline] same a b = String.length a = String.length b && String.equal a b

let create () = { by_text = Texts.empty; count = 0 }
let find t text = Texts.find_opt text t.by_text

let add t text =
  match find t text with
  | Some n -> n
  | None ->
      let n = { text; number = t.count } in
      t.count <- t.count + 1;
      t.by_text <- Texts.add text n t.by_text;
      n

(* Members in the order of their names' numbers, for [search]. *)
let sorted (name : 'a -> name) (members : 'a array) =
  let out = Array.copy members in
  Array.stable_sort (fun a b -> Int.compare (name a).number (name b).number) out;
  out

(* The member with the number [k] among [sorted] ones. *)
let search (name : 'a -> name) (members : 'a array) k =
  let rec go lo hi =
    if lo >= hi then None
    else
      let mid = (lo + hi) / 2 in
      let n = (name members.(mid)).number in
      if n = k then Some members.(mid) else if n < k then go (mid + 1) hi else go lo mid
  in
  go 0 (Array.length members)
