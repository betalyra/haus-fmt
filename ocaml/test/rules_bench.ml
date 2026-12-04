(* The cost of checking std/time's types with the rule language against the
   hand-written checker ([Time_rule]): the String cases of
   test-suite/rules/cases/std-time.batch, per type, in nanoseconds per check.

     rules_bench.exe [ROUNDS]    from anywhere inside the repository *)

open Haus

let repo =
  let rec up d n =
    if Sys.file_exists (Filename.concat d "test-suite/rules/README.md") then d
    else if n = 0 then failwith "test-suite not found"
    else up (Filename.dirname d) (n - 1)
  in
  up (Sys.getcwd ()) 8

let read path = In_channel.with_open_bin path In_channel.input_all

let types = [ "Date"; "Time"; "DateTime"; "Instant"; "ZonedDateTime"; "Duration"; "YearMonth"; "TimeZone" ]

(* The String lines of the batch's first section: TYPE HEX. *)
let cases () =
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

let () =
  let rounds = if Array.length Sys.argv > 1 then int_of_string Sys.argv.(1) else 20_000 in
  let sc = Schema.check_text (read (Filename.concat repo "test-suite/rules/schemas/std-time.schema.haus")) in
  let all = cases () in
  Printf.printf "%-14s %6s %10s %10s %7s\n" "type" "cases" "hand ns" "rules ns" "ratio";
  let total_h = ref 0. and total_r = ref 0. in
  List.iter
    (fun ty ->
      let ss = Array.of_list (List.filter_map (fun (t, s) -> if t = ty then Some s else None) all) in
      let rule = List.assoc ty sc.rules in
      let agree = Array.for_all (fun s -> (Time_rule.check ty s = None) = (Rule_eval.check rule (Decoded.Case (ty, [ Decoded.Str s ], false)) = None)) ss in
      let hand () = for _ = 1 to rounds do Array.iter (fun s -> ignore (Sys.opaque_identity (Time_rule.check ty s))) ss done in
      let rules () =
        for _ = 1 to rounds do
          Array.iter (fun s -> ignore (Sys.opaque_identity (Rule_eval.check rule (Decoded.Case (ty, [ Decoded.Str s ], false))))) ss
        done
      in
      hand (); rules ();
      let th = time hand and tr = time rules in
      let n = float_of_int (rounds * Array.length ss) in
      total_h := !total_h +. th;
      total_r := !total_r +. tr;
      Printf.printf "%-14s %6d %10.0f %10.0f %6.2fx%s\n" ty (Array.length ss) (th /. n *. 1e9) (tr /. n *. 1e9) (tr /. th)
        (if agree then "" else "  (verdicts differ)"))
    types;
  Printf.printf "%-14s %6s %10s %10s %6.2fx\n" "all" "" "" "" (!total_r /. !total_h)
