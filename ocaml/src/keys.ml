(* The keys of a record, for finding a key twice: a few are compared one by
   one, more are looked up in a table by their hashes. Hashes can be made to
   collide, so a key looks at no more than [max_probes] places of the table:
   where those don't do, the keys go into a sorted set. So no keys make it
   slower than O(n log n) (spec §7.1). *)

module Strings = Set.Make (String)

type kept =
  | Few of string list
  | Table of int array * string array
      (** a power of two of places: the hash of the key there, 0 at a free one, and the key *)
  | Sorted of Strings.t

type t = { mutable count : int; mutable kept : kept }

let create () = { count = 0; kept = Few [] }
let max_few = 16
let max_probes = 64

(* A hash of all bytes, never 0. *)
let hash k =
  let n = String.length k in
  let mix h w =
    let h = h lxor w in
    let h = (h lxor (h lsr 32)) * 0x1E3779B97F4A7C15 in
    h lxor (h lsr 40)
  in
  let rec words h i = if i + 8 < n then words (mix h (Int64.to_int (Utf8.word k i))) (i + 8) else h in
  let rec bytes h i = if i < n then bytes ((h lsl 8) lor Char.code (String.unsafe_get k i)) (i + 1) else h in
  (if n >= 8 then mix (words n 0) (Int64.to_int (Utf8.word k (n - 8))) else mix n (bytes 0 0)) lor 1

let rec among k = function [] -> false | x :: rest -> Names.same k x || among k rest

(* The place of the key [k] with the hash [h], or the free one for it, or -1
   when it is neither among the first [max_probes] places. *)
let place hashes keys k h =
  let last = Array.length hashes - 1 in
  let rec go i probes =
    if probes = 0 then -1
    else
      let at = hashes.(i) in
      if at = 0 || (at = h && Names.same k keys.(i)) then i else go ((i + 1) land last) (probes - 1)
  in
  go ((h lsr 1) land last) max_probes

(* A table of [size] places with the keys [ks], which are distinct, or the
   sorted set of them. *)
let table size ks =
  let hashes = Array.make size 0 and keys = Array.make size "" in
  let put k =
    let h = hash k in
    let i = place hashes keys k h in
    if i >= 0 then begin
      hashes.(i) <- h;
      keys.(i) <- k
    end;
    i >= 0
  in
  if List.for_all put ks then Table (hashes, keys) else Sorted (Strings.of_list ks)

let listed hashes keys = List.filteri (fun i _ -> hashes.(i) <> 0) (Array.to_list keys)

let mem t k =
  match t.kept with
  | Few ks -> among k ks
  | Sorted ks -> Strings.mem k ks
  | Table (hashes, keys) ->
      let i = place hashes keys k (hash k) in
      i >= 0 && hashes.(i) <> 0

(* Adds a key. Whether it is a new one. *)
let rec add t k =
  match t.kept with
  | Few ks when t.count = max_few ->
      t.kept <- table (4 * max_few) ks;
      add t k
  | Few ks ->
      let fresh = not (among k ks) in
      if fresh then begin
        t.kept <- Few (k :: ks);
        t.count <- t.count + 1
      end;
      fresh
  | Sorted ks ->
      let fresh = not (Strings.mem k ks) in
      if fresh then t.kept <- Sorted (Strings.add k ks);
      fresh
  | Table (hashes, keys) ->
      let h = hash k in
      let i = place hashes keys k h in
      if i < 0 then begin
        t.kept <- Sorted (Strings.of_list (listed hashes keys));
        add t k
      end
      else
        let fresh = hashes.(i) = 0 in
        if fresh then begin
          hashes.(i) <- h;
          keys.(i) <- k;
          t.count <- t.count + 1;
          let size = Array.length hashes in
          if 2 * t.count > size then t.kept <- table (2 * size) (listed hashes keys)
        end;
        fresh
