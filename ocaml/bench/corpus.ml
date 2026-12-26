(* The exported corpus (bench/.out/<source>/corpus, as `bench convert` writes
   it), and what the tasks read and write, prepared and checked once before
   the timing. *)

open Haus
open Settings

type document = {
  id : string;
  root : string;  (** the name of its type in the schema *)
  haus : string;  (** minimised, the wire form *)
  pretty : string;
  json : string;  (** minified *)
}

type t = {
  documents : document list;
  all_haus : string;  (** every document as one haus stream *)
  all_json : string;  (** and as one JSON array *)
  defs : Types.def list;
  values : Value.t list;
  decoded : Decode.t list;
  json_values : Yojson.Safe.t list;
  json_all : Yojson.Safe.t;
  json_not_stable : int;  (** the documents Yojson writes back as another document *)
}

let minimised = Layout.write Layout.Minimised
let compact = Layout.write Layout.Compact
let write_stream = Layout.write_all ~options:(Layout.options ~stream:true ()) Layout.Minimised

let decode def value =
  match Decode.decode_value def value with Ok decoded -> decoded | Error e -> raise (Decode.Failed e)

(* The typed write: the decoded value encoded, with the checks of a value built in code. *)
let typed_write decoded = minimised (Decode.encode decoded)

(* JSON text as a haus value with every number's literal, to compare two
   texts by haus's equality (exact numbers, member order aside). The binding
   reads no JSON itself. *)
let exact_json text =
  let rec value : Yojson.Raw.t -> Value.t = function
    | `Null -> Value.variant "None" []
    | `Bool b -> Value.variant (if b then "True" else "False") []
    | `Intlit n | `Floatlit n -> Value.number n
    | `Stringlit s -> Value.string (Yojson.Safe.Util.to_string (Yojson.Safe.from_string s))
    | `List xs -> Value.array (List.map value xs)
    | `Assoc members -> Value.record (List.map (fun (key, v) -> (key, value v)) members)
  in
  value (Yojson.Raw.from_string text)

(* The other languages' checks: what is timed gives the right values. *)
let check c =
  let document d (value, (def, decoded)) =
    about d.id (fun () ->
        if minimised value <> d.haus then fail "%s: parse, then write minimised, is not the same text" d.id;
        if not (Canonical.equals (Parser.parse d.pretty) value) then fail "%s: the pretty text reads as another value" d.id;
        ignore (decode def (Parser.parse (typed_write decoded))))
  in
  List.iter2 document c.documents (List.combine c.values (List.combine c.defs c.decoded));
  let stream = about "all.haus" (fun () -> Parser.parse_all c.all_haus) in
  if not (List.equal Canonical.equals stream c.values) then fail "the haus corpus stream reads as other values";
  if write_stream c.values <> c.all_haus then fail "the haus corpus stream isn't what write_all writes for the documents";
  match c.json_all with
  | `List xs when List.length xs = List.length c.values -> ()
  | _ -> fail "the JSON corpus array has the wrong length"

let load settings source =
  let dir = Filename.concat (Filename.concat settings.out source) "corpus" in
  let file name = Filename.concat dir name in
  let index_path = file "index.haus" in
  if not (Sys.file_exists index_path) then
    fail "no corpus for %s in %s: run `pnpm --filter haus-bench convert` (from typescript/) first" source dir;
  let index = read_value index_path in
  let field = text index_path in
  let documents =
    List.map
      (fun entry ->
        let name = file (field "file" entry) in
        {
          id = field "id" entry;
          root = field "root" entry;
          haus = read (name ^ ".haus");
          pretty = read (name ^ ".pretty.haus");
          json = read (name ^ ".json");
        })
      (items index_path "documents" index)
  in
  if documents = [] then fail "%s: no documents: run convert first" source;
  let schema = about "the schema" (fun () -> Schema.check_text (read (file (field "schema" index)))) in
  let def d =
    match Schema.find schema d.root with Some def -> def | None -> fail "%s: no type %s in the schema" d.id d.root
  in
  let defs = List.map def documents in
  let values = List.map (fun d -> about d.id (fun () -> Parser.parse d.haus)) documents in
  let json_values = List.map (fun d -> Yojson.Safe.from_string d.json) documents in
  let all_json = read (file "all.json") in
  let changed d json = not (Canonical.equals (exact_json d.json) (exact_json (Yojson.Safe.to_string json))) in
  let c =
    {
      documents;
      all_haus = read (file "all.haus");
      all_json;
      defs;
      values;
      decoded = List.map2 (fun d (def, value) -> about d.id (fun () -> decode def value)) documents (List.combine defs values);
      json_values;
      json_all = Yojson.Safe.from_string all_json;
      json_not_stable = List.length (List.filter Fun.id (List.map2 changed documents json_values));
    }
  in
  check c;
  c
