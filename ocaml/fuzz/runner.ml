(* The fuzzer's runner (fuzz/README.md): reads DIR/00000.haus … DIR/{N-1}.haus
   and prints one line per file.

     runner DIR N                       parse:      ok <values> | err LINE COLUMN CODE REASON
     runner --stream DIR N              the stream reader, in chunks of [1,2,3,5,8,13,64][(i+k) % 7]
     runner --stream-stdin              one stream from stdin, each value dropped: ok COUNT (timing.ts --flat)
     runner --canonical DIR N           ok <canonical forms as a JSON array>
     runner --format STYLE [--indent N] [--width N] DIR N    ok <the formatted text as a JSON string>
     runner --write STYLE [--indent N] [--width N] DIR N     ok {"values": [...], "file": ...}
     (with --stream too: formatted and written with the stream option of spec §11; "file" stays the key)
     runner --schema-check FILE         lines HEX, schema files: ok | err LINE COLUMN CODE REASON
     runner --rule FILE                 lines TYPE HEX, values of the official packages' types:
                                        ok <canonical> | err <place> <code> <reason>
     runner --schema FILE               lines SUITE TYPE HEX, values decoded with the suite's schema:
                                        ok <canonical> | err <place> <code> <reason>
     runner --all-errors FILE           lines SUITE TYPE MODE HEX, data checked with every error / hints:
                                        ok [{"kind":...,"code":...,"place":...,"line":...,"column":...}, ...]
     runner --limits FILE               lines DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX, each with its
                                        limits: ok <canonical forms> | err PLACE CODE REASON | skip REASON
   Every mode's error is err LINE COLUMN CODE REASON, 0 0 where there is no place.

   Values are printed in the fuzzer's JSON encoding (num, bytes, rec, tag,
   args: the suite's keys without their underscore, as fuzz/README.md, "The line formats"). *)

open Haus

let sizes = [| 1; 2; 3; 5; 8; 13; 64 |]

let one_line s = String.map (fun c -> if c = '\n' || c = '\r' then ' ' else c) s

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Json_out.add_json_string b s;
  Buffer.contents b

let json_array f xs = "[" ^ String.concat "," (List.map f xs) ^ "]"

let err (e : Error.t) =
  match e.place with
  | Error.At (l, c) -> Printf.sprintf "err %d %d %s %s" l c e.code (one_line e.message)
  | _ -> Printf.sprintf "err 0 0 %s %s" e.code (one_line e.message)

let chunked ?limits i text =
  let r = Stream.create ?limits () in
  let out = ref [] in
  let each v = out := v :: !out in
  let at = ref 0 and k = ref 0 in
  while !at < String.length text do
    (* The pieces of a text over 1 MiB (--limits) are of 64 KiB. *)
    let size = if String.length text > 1 lsl 20 then 1 lsl 16 else sizes.((i + !k) mod 7) in
    let n = min (String.length text - !at) size in
    Stream.push r (String.sub text !at n) each;
    at := !at + n;
    incr k
  done;
  Stream.finish r each;
  List.rev !out

let style_of = function
  | "pretty" -> Layout.Pretty
  | "compact" -> Layout.Compact
  | "minimised" | "minimized" -> Layout.Minimised
  | s -> failwith ("unknown style " ^ s)

let lines file = In_channel.with_open_bin file In_channel.input_all |> String.split_on_char '\n' |> List.filter (( <> ) "")

let of_hex h = String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))

(* --schema-check FILE: lines HEX, a schema file's bytes; ok | err LINE COLUMN CODE REASON *)
let schema_check file =
  List.iter
    (fun h ->
      let line =
        match Lines.compile_schema_text (of_hex h) with
        | () -> "ok"
        | exception Error.Haus_error e -> err e
        | exception e -> "err 0 0 crash " ^ one_line (Printexc.to_string e)
      in
      print_endline line)
    (lines file)

(* --limits FILE (fuzz/README.md, "Limits"): each case with limits of its own. KIND says
   what is done with the bytes: parse (one value), stream (in pieces) or write:
   parsed with the default limits, then encoded as an Any with the case's.
   PLACE is LINE:COLUMN in haus text, else the path. No JSON here: skip. *)
let limits_line anything i line =
  match String.split_on_char ' ' line with
  | [ depth; number; exponent; length; kind; hex ] -> (
      let text = of_hex hex in
      let n = int_of_string in
      let forms vs = "ok " ^ String.concat "," (List.map Canonical.canonical vs) in
      try
        let limits =
          Limits.make ~max_depth:(n depth) ~max_number_length:(n number) ~max_exponent:(n exponent) ~max_text_length:(n length) ()
        in
        match kind with
        | "parse" -> forms [ Parser.parse ~limits text ]
        | "stream" -> forms (chunked ~limits i text)
        | "write" -> forms [ Decode.encode ~limits anything (Any (Parser.parse text)) ]
        | _ -> "skip no JSON"
      with
      | Error.Haus_error e ->
          let place = match e.place with At (l, c) -> Printf.sprintf "%d:%d" l c | Path p -> p | Nowhere -> "$" in
          Printf.sprintf "err %s %s %s" place e.code (one_line e.message)
      | Decode.Failed e -> Printf.sprintf "err %s %s %s" e.path e.code (one_line e.message))
  | _ -> "crash bad line"

let limits_file file =
  let c = Packages.compile (Packages.Text "type A = Any") in
  let anything = Option.get (Packages.find c "A") in
  List.iteri (fun i l -> print_endline (limits_line anything i l)) (lines file)

(* --stream-stdin: one stream from standard input in 64 KiB chunks, each value
   dropped once counted (the timing suite's flat-memory check). *)
let stream_stdin () =
  set_binary_mode_in stdin true;
  let line =
    try Printf.sprintf "ok %d" (Seq.length (Stream.values (Stream.pieces_of_channel stdin)))
    with Error.Haus_error e -> err e
  in
  print_endline line

let () =
  let args = List.tl (Array.to_list Sys.argv) in
  match args with
  | [ "--stream-stdin" ] -> stream_stdin ()
  | [ "--limits"; file ] -> limits_file file
  | [ "--schema-check"; file ] -> schema_check file
  | [ "--rule"; file ] -> Lines.rule_batch (lines file) |> List.iter print_endline
  | [ "--schema"; file ] -> Lines.schema_batch (lines file) |> List.iter print_endline
  | [ "--all-errors"; file ] -> Lines.all_errors_batch (lines file) |> List.iter print_endline
  | _ ->
  let mode = ref `Parse and indent = ref None and width = ref None and stream = ref false in
  let rec opts = function
    | "--stream" :: r -> stream := true; opts r
    | "--canonical" :: r -> mode := `Canonical; opts r
    | "--format" :: s :: r -> mode := `Format (style_of s); opts r
    | "--write" :: s :: r -> mode := `Write (style_of s); opts r
    | "--indent" :: n :: r -> indent := Some (int_of_string n); opts r
    | "--width" :: n :: r -> width := Some (int_of_string n); opts r
    | rest -> rest
  in
  let dir, n = match opts args with [ d; n ] -> (d, int_of_string n) | _ -> failwith "usage: runner [mode] DIR N" in
  (* [--stream] alone reads through the stream reader; with [--format] or
     [--write] it is the stream option of spec §11. *)
  if !stream && !mode = `Parse then mode := `Stream;
  let options = Layout.options ?indent:!indent ?width:!width ~stream:!stream () in
  for i = 0 to n - 1 do
    let text = In_channel.with_open_bin (Filename.concat dir (Printf.sprintf "%05d.haus" i)) In_channel.input_all in
    let line =
      try
        match !mode with
        | `Parse -> "ok " ^ json_array (Json_out.to_string ~prefix:"") (Parser.parse_all text)
        | `Stream -> "ok " ^ json_array (Json_out.to_string ~prefix:"") (chunked i text)
        | `Canonical -> "ok " ^ json_array (fun v -> json_string (Canonical.canonical v)) (Parser.parse_all text)
        | `Format style -> "ok " ^ json_string (Layout.format ~options style text)
        | `Write style ->
            let vs = Parser.parse_all text in
            (* "file" is write_all, with the stream option under --stream. *)
            Printf.sprintf "ok {\"values\":%s,\"file\":%s}"
              (json_array (fun v -> json_string (Layout.write ~options style v)) vs)
              (json_string (Layout.write_all ~options style vs))
      with Error.Haus_error e -> err e
    in
    print_endline line
  done
