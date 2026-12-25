(* The cost of checking std/time's types with the rule engine, on the
   rules of the built-in std/time (spec/std/time.schema.haus): the String
   cases of test-suite/rules/cases/std-time.batch, valid and invalid apart,
   per type, in nanoseconds per check (the best of 15 rounds).

     rules_bench.exe [SECONDS-PER-TYPE]    from anywhere inside the repository *)

open Haus

let repo =
  let rec up d n =
    if Sys.file_exists (Filename.concat d "test-suite/rules/README.md") then d
    else if n = 0 then failwith "test-suite not found"
    else up (Filename.dirname d) (n - 1)
  in
  up (Sys.getcwd ()) 8

let read path = In_channel.with_open_bin path In_channel.input_all

(* The String lines of the batch's first section: TYPE HEX. *)
let cases types =
  let lines = String.split_on_char '\n' (read (Filename.concat repo "test-suite/rules/cases/std-time.batch")) in
  let rec skip = function [] -> [] | l :: r -> if l = "=== cases" then r else skip r in
  let rec take acc = function
    | [] -> List.rev acc
    | l :: _ when String.starts_with ~prefix:"=== " l -> List.rev acc
    | l :: r -> (
        match String.split_on_char ' ' l with
        | ty :: h :: _ when List.mem ty types -> take ((ty, Option.get (Rule_batch.of_hex h)) :: acc) r
        | _ -> take acc r)
  in
  take [] (skip lines)

let time f =
  let t0 = Unix.gettimeofday () in
  f ();
  Unix.gettimeofday () -. t0

(* ns per check of each of [ss], about [seconds] in all *)
let per_check seconds check ss =
  let run rounds () = for _ = 1 to rounds do Array.iter (fun s -> ignore (Sys.opaque_identity (check s))) ss done in
  let r = ref 16 in
  while time (run !r) < 0.02 do r := !r * 2 done;
  let rounds = max 1 (int_of_float (float !r *. seconds /. 0.02) / 15) in
  let best = List.fold_left min infinity (List.init 15 (fun _ -> time (run rounds))) in
  best /. float (rounds * Array.length ss) *. 1e9

let () =
  let seconds = if Array.length Sys.argv > 1 then float_of_string Sys.argv.(1) else 1.0 in
  let sc = Schema.check_text (Official.std_time) in
  let types = List.map fst sc.defs in
  let all = cases types in
  Printf.printf "%-14s %6s %10s %8s %10s\n" "type" "valid" "ns/check" "invalid" "ns/check";
  List.iter
    (fun ty ->
      let rule = List.assoc ty sc.rules in
      let check s = fst (Rule_eval.check rule (Decoded.Case (ty, [ Decoded.Str s ], false))) in
      let mine = List.filter_map (fun (t, s) -> if t = ty then Some s else None) all in
      let valid = Array.of_list (List.filter (fun s -> check s = None) mine) in
      let invalid = Array.of_list (List.filter (fun s -> check s <> None) mine) in
      let ns ss = if Array.length ss = 0 then nan else per_check (seconds /. 2.) check ss in
      Printf.printf "%-14s %6d %10.0f %8d %10.0f\n%!" ty (Array.length valid) (ns valid) (Array.length invalid) (ns invalid))
    types
