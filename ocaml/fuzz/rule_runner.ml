(* The rule language's batch runner (test-suite/rules/formats.md, Appendix A):

     rule_runner DIR N

   reads DIR/00000.rules and DIR/00000.cases … for k below N and prints the
   output of each, in order. Exits 1, after what it has printed, when it
   can't read its input. *)

open Haus

let read file = In_channel.with_open_bin file In_channel.input_all

let () =
  match Array.to_list Sys.argv with
  | [ _; dir; n ] -> (
      match int_of_string_opt n with
      | None -> prerr_endline "rule_runner: N is no number"; exit 1
      | Some n ->
          for k = 0 to n - 1 do
            let name ext = Filename.concat dir (Printf.sprintf "%05d.%s" k ext) in
            match (read (name "rules"), read (name "cases")) with
            | rules, cases -> List.iter print_endline (Rule_batch.run k rules cases)
            | exception Sys_error e -> prerr_endline ("rule_runner: " ^ e); exit 1
          done)
  | _ -> prerr_endline "usage: rule_runner DIR N"; exit 1
