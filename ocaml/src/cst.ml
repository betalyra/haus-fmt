(* The syntax tree a document is parsed to: its values with their source
   spellings, and the comments, line breaks and commas between tokens, which
   the formatter (spec §11) lays out. *)

(* What stands between two tokens: line breaks, comments (their text as
   written, CR LF read as LF) and a separating comma. Spaces and tabs are not
   kept. *)
type trivia = Nl | Comment of string | Comma

type node =
  | Scalar of Value.t * spelling
  | Arr of items
  | Rec of fields
  | Tag of string
  | Args of string * items  (** Tag( … ) *)
  | Payload of string * fields  (** Tag { … } *)
  | Built of Value.t  (** a value without source text; [expand] looks into it *)

and spelling =
  | Source of string  (** a number, `"…"` string or byte string as written *)
  | Block  (** a block string, written from its value *)
  | Generated  (** no source text: written from the value *)

(* The entries of a container (or of a file): the trivia after the opening
   bracket, then each entry with the trivia that follows it (up to the next
   entry or the closer, a comma included). *)
and items = { lead : trivia list; items : (node * trivia list) list }
and fields = { flead : trivia list; fields : (field * trivia list) list }

and field = {
  key : string;
  before_colon : trivia list;
  after_colon : trivia list;
  value : node;
}

let rec value (n : node) : Value.t =
  match n with
  | Scalar (v, _) -> v
  | Arr { items; _ } -> Value.Unsafe.array (List.map (fun (n, _) -> value n) items)
  | Rec { fields; _ } -> Value.Unsafe.record (List.map (fun (f, _) -> (f.key, value f.value)) fields)
  | Tag t -> Value.Unsafe.variant t []
  | Args (t, { items; _ }) -> Value.Unsafe.variant t (List.map (fun (n, _) -> value n) items)
  | Payload (t, f) -> Value.Unsafe.variant t [ value (Rec f) ]
  | Built v -> v

(* One level of a value built in code: no comments, every scalar written from
   its value. The parts stay as they are, so that a value that shares parts
   isn't copied for each place. *)
let expand (n : node) : node =
  let items xs = { lead = []; items = List.map (fun x -> (Built x, [])) xs } in
  let fields fs =
    { flead = []; fields = List.map (fun (key, x) -> ({ key; before_colon = []; after_colon = []; value = Built x }, [])) fs }
  in
  match n with
  | Built (Number _ as v) | Built (String _ as v) | Built (Bytes _ as v) -> Scalar (v, Generated)
  | Built (Array (xs, _)) -> Arr (items xs)
  | Built (Record (fs, _)) -> Rec (fields fs)
  | Built (Variant (t, [], _)) -> Tag t
  | Built (Variant (t, [ Record (fs, _) ], _)) -> Payload (t, fields fs)
  | Built (Variant (t, args, _)) -> Args (t, items args)
  | n -> n
