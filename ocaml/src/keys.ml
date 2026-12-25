(* The keys of a record, for finding a key twice: a few are compared one by
   one, more are kept in a sorted set, so that no keys make it slower than
   O(n log n) (spec §7.1). Never a hash table: OCaml's hash of a string has
   collisions whatever its seed. *)

module Strings = Set.Make (String)

type t = { few : string list; count : int; many : Strings.t }

let empty = { few = []; count = 0; many = Strings.empty }
let max_few = 8

let mem k t = if t.count <= max_few then List.exists (String.equal k) t.few else Strings.mem k t.many

let add k t =
  if t.count < max_few then { t with few = k :: t.few; count = t.count + 1 }
  else
    let many = if t.count = max_few then Strings.of_list t.few else t.many in
    { few = []; count = t.count + 1; many = Strings.add k many }
