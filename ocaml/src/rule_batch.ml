(* The batch format of differential runners (rules.md Appendix A): one rules
   file and its case lines give the runner's output lines. No files are read
   here: the caller hands over their bytes. *)

let hex s =
  let b = Buffer.create (2 * String.length s) in
  String.iter (fun c -> Buffer.add_string b (Printf.sprintf "%02x" (Char.code c))) s;
  Buffer.contents b

let of_hex h =
  let ok = String.length h mod 2 = 0 && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) h in
  if not ok then None else Some (String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2))))

type loaded = {
  file : Schema_ast.file;
  rules : Rule_load.file_rules;
  strict : (Schema.checked, string) result Lazy.t;  (** the file's types as a schema binding compiles them, for `=` lines *)
}

(* A rules file read as a package's schema.haus, with the errors of core §14
   left out (Appendix A, "What a runner leaves out"). *)
let load (text : string) : (loaded, string) result =
  match Utf8.first_invalid text with
  | Some _ -> Error "invalid-utf8"
  | None -> (
      match Schema_parser.parse text with
      | exception Error.Haus_error e ->
          Error (if e.code = "rule-too-large" || e.code = "number-too-long" then e.code else "schema-syntax")
      | file -> (
          let resolve _ = Ptbl.create 0 in
          match Schema.check ~lenient:true ~id_prefix:"./schema" ~resolve file with
          | exception Error.Haus_error e -> Error e.code
          | checked ->
              let strict =
                lazy
                  (match Schema.check ~id_prefix:"./schema" ~resolve:Schema.no_resolver { file with imports = [] } with
                  | c -> Ok c
                  | exception Error.Haus_error e -> Error e.code)
              in
              Ok { file; rules = checked.rules; strict }))

let not_a_type = hex "not a type of these rules"

(* The answer to one case line (without its key and number). *)
let case (l : loaded) (line : string) : string =
  let fields = String.split_on_char ' ' line in
  let ty = match fields with t :: _ -> t | [] -> "" in
  let h = match fields with _ :: h :: _ -> h | _ -> "" in
  match of_hex h with
  | None -> "err bad-hex"
  | Some s when Utf8.first_invalid s <> None -> "err invalid-utf8"
  | Some s -> (
      let kind, name =
        if String.length ty > 0 && (ty.[0] = '@' || ty.[0] = '=') then (ty.[0], String.sub ty 1 (String.length ty - 1)) else (' ', ty)
      in
      let is_type = List.exists (fun (d : Schema_ast.def) -> d.name = name) l.file.defs in
      let answer = function None -> "ok" | Some m -> "no " ^ hex m in
      if not is_type then "no " ^ not_a_type
      else
        match kind with
        | '@' -> ( match List.assoc_opt name l.rules with None -> "ok" | Some r -> answer (Rule_eval.check_tag r s))
        | ' ' -> (
            match List.assoc_opt name l.rules with
            | None -> "ok"
            | Some r -> answer (Rule_eval.check r (Decoded.Case (name, [ Decoded.Str s ], false))))
        | _ -> (
            match Lazy.force l.strict with
            | Error code -> "err " ^ code
            | Ok c -> (
                match Schema.find c name with
                | None -> "err unknown-type"
                | Some d when d.arity > 0 -> "err unknown-type"
                | Some d -> (
                    let issues = Decode.read_text ~first:true ~hints:false d s (fun _ _ -> ()) in
                    match List.find_opt (function Decode.Hint _ | Decode.Stopped _ -> false | _ -> true) issues with
                    | None -> "ok"
                    | Some (Decode.Syntax e) -> "err " ^ e.code
                    | Some (Decode.Err { code = "rule-rejected"; path; message; detail }) ->
                        let own = detail = Some d.id in
                        if path = "$" && own then "no " ^ hex message else Printf.sprintf "at %s %s" path (hex message)
                    | Some (Decode.Err e) -> "err " ^ e.code
                    | Some (Decode.Hint _ | Decode.Stopped _) -> "ok"))))

(* The output of section [k]: its rules file and the text of its cases. *)
let run (k : int) (rules : string) (cases : string) : string list =
  let key = Printf.sprintf "%05d" k in
  match load rules with
  | Error code -> [ Printf.sprintf "%s load err %s" key code ]
  | Ok l ->
      let lines =
        String.split_on_char '\n' cases
        |> List.map (fun x -> if String.length x > 0 && x.[String.length x - 1] = '\r' then String.sub x 0 (String.length x - 1) else x)
        |> List.filter (fun x -> String.trim x <> "")
      in
      (key ^ " load ok") :: List.mapi (fun i x -> Printf.sprintf "%s %d %s" key i (case l x)) lines
