(* The official rules' vectors (test-suite/README.md, "Rule vectors"):
   extensions/<name>/rules/<rule>.vectors.haus, decoded with the built-in
   package and its rules, then once more with the vector's codecs
   (`looser`, `reshaped`), and through the check-only mode. *)

open Haus

let field v k = match v with Value.Record fs -> List.assoc_opt k fs | _ -> None
let str v k = match field v k with Some (Value.String s) -> s | _ -> failwith ("no string " ^ k)
let str_opt v k = match field v k with Some (Value.String s) -> Some s | _ -> None
let strings v k = match field v k with Some (Value.Array l) -> List.filter_map (function Value.String s -> Some s | _ -> None) l | _ -> []

let show (e : Decode.error) =
  Printf.sprintf "%s at %s%s: %s" e.code e.path
    (match e.detail with Some (t, Some r) -> Printf.sprintf " (%s, %s)" t r | Some (t, None) -> " (" ^ t ^ ")" | None -> "")
    e.message

(* A codec of the runner's for each type named: [looser] accepts every value
   of the type's schema; [reshaped] also wraps it in a host value of its own. *)
let codecs ~pkg ~wrap names =
  List.map
    (fun n ->
      let id = pkg ^ "@1#" ^ n in
      (id, { Decode.cdecode = (fun x -> Ok (if wrap then Decode.Hosted (id, x) else x)); cencode = (fun x -> x) }))
    names

let run ~root ~check =
  let ext = Filename.concat (Filename.dirname root) "extensions" in
  List.iter
    (fun (dir, _, schema) ->
      let pkg = "@haus-fmt/" ^ dir in
      let types = List.map (fun (d : Schema_ast.def) -> d.name) (Schema_parser.parse schema).defs in
      let text =
        Printf.sprintf "import %s@1 (%s)\n%s" pkg (String.concat ", " types)
          (String.concat "\n" (List.map (fun t -> Printf.sprintf "type T%s = %s" t t) types))
      in
      let compile ?(shape = false) cs =
        Packages.compile ~shape_only:(if shape then [ pkg ] else []) ~codecs:cs (Packages.Text text)
      in
      let rules_dir = Filename.concat (Filename.concat ext dir) "rules" in
      Sys.readdir rules_dir |> Array.to_list |> List.sort compare
      |> List.filter (fun f -> Filename.check_suffix f ".vectors.haus")
      |> List.iter (fun f ->
             let rule = Filename.chop_suffix f ".vectors.haus" in
             let vectors = Parser.parse_all (In_channel.with_open_bin (Filename.concat rules_dir f) In_channel.input_all) in
             List.iteri
               (fun i (v : Value.t) ->
                 match v with
                 | Value.Variant (kind, [ v ]) ->
                     let ty = str v "type" and value = str v "value" in
                     let name = Printf.sprintf "%s#%d %s %s" rule i ty value in
                     let decode c = let d = Option.get (Packages.find c ("T" ^ ty)) in Decode.decode_value ~cfg:c.config d (Parser.parse value) in
                     let checked c =
                       let d = Option.get (Packages.find c ("T" ^ ty)) in
                       List.filter_map (function Decode.Err e -> Some e | _ -> None) (Decode.read_text ~cfg:c.config ~first:false ~hints:false d value (fun _ _ -> ()))
                     in
                     let suite = "vectors-" ^ dir in
                     if kind = "Accept" then begin
                       let want = Option.value (str_opt v "output") ~default:value in
                       let want = Layout.write Layout.Compact (Parser.parse want) in
                       let accept label c =
                         match decode c with
                         | Ok x ->
                             let got = Layout.write Layout.Compact (Decode.encode x) in
                             check suite (name ^ label) (got = want && checked c = []) (fun () -> "wrote " ^ got ^ ", want " ^ want)
                         | Error e -> check suite (name ^ label) false (fun () -> "rejected: " ^ show e)
                       in
                       accept "" (compile []);
                       match strings v "reshaped" with [] -> () | l -> accept " (reshaped)" (compile (codecs ~pkg ~wrap:true l))
                     end
                     else begin
                       let shape_ok = match decode (compile ~shape:true []) with Ok _ -> true | Error _ -> false in
                       let reject label c first =
                         match decode c with
                         | Ok _ -> check suite (name ^ label) false (fun () -> "accepted")
                         | Error e ->
                             let ok =
                               shape_ok && e.code = "rule-rejected"
                               && (match e.detail with Some (t, Some r) -> r = rule && String.length t > String.length pkg && String.sub t 0 (String.length pkg) = pkg | _ -> false)
                               && (match first with None -> true | Some (f : Decode.error) -> f.path = e.path && f.detail = e.detail)
                               && (match checked c with [ ce ] -> ce.code = e.code && ce.path = e.path | _ -> false)
                             in
                             check suite (name ^ label) ok (fun () -> (if shape_ok then "" else "(the shape rejects it) ") ^ show e)
                       in
                       let c = compile [] in
                       reject "" c None;
                       match (strings v "looser", decode c) with
                       | [], _ -> ()
                       | l, Error e -> reject " (looser)" (compile (codecs ~pkg ~wrap:false l)) (Some e)
                       | _, Ok _ -> ()
                     end
                 | _ -> ())
               vectors))
    Official.all
