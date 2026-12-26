(* Where a writer puts its text: in memory, or in pieces into a sink (spec
   §7.1, "Memory of writers"). The text is counted against the text limit of
   formatted text (spec §11, "Sizes") as it is written, before it is passed on. *)

(* A function is given the text in pieces, each of whole characters. *)
type sink = Buffer of Buffer.t | Channel of out_channel | Function of (string -> unit)

(* How many bytes are collected before they are counted and passed on. *)
let piece = 16 * 1024

type t = {
  b : Buffer.t;  (** what isn't passed on yet *)
  pass : (Buffer.t -> unit) option;  (** [None] keeps the whole text in [b] *)
  limit : int option;  (** characters: of each item with [items], or of all *)
  items : bool;
  mutable item : int;  (** the item being written *)
  mutable chars : int;  (** its characters counted, or those of the whole text *)
  mutable counted : int;  (** the bytes of [b] that are counted *)
}

(* The most bytes that are set aside before anything is written. *)
let max_size = 16 * 1024 * 1024

(* [size]: about how many bytes will be written, for a text that is kept. *)
let make ?limit ?(items = false) ?(size = 0) sink =
  let pass =
    Option.map
      (function
        | Buffer out -> fun b -> Buffer.add_buffer out b
        | Channel out -> fun b -> Buffer.output_buffer out b
        | Function f -> fun b -> f (Buffer.contents b))
      sink
  in
  let size = if Option.is_some sink then 256 else Int.max 256 (Int.min size max_size) in
  { b = Buffer.create size; pass; limit; items; item = 0; chars = 0; counted = 0 }

let pass_on o =
  match o.pass with
  | Some pass when Buffer.length o.b > 0 ->
      pass o.b;
      Buffer.clear o.b;
      o.counted <- 0
  | _ -> ()

let too_long o limit =
  (* the sink gets what is counted: the items before, and a part of this one *)
  Buffer.truncate o.b o.counted;
  pass_on o;
  Error.raise_path "text-too-long"
    (if o.items then Printf.sprintf "$[%d]" o.item else "$")
    (Printf.sprintf "the text written is longer than %d characters" limit)

(* Counts what was written since the last call. *)
let count o =
  match o.limit with
  | None -> o.counted <- Buffer.length o.b
  | Some limit ->
      let n = Buffer.length o.b in
      (* a character has at least one byte *)
      if n - o.counted > 0 then begin
        for i = o.counted to n - 1 do
          if Char.code (Buffer.nth o.b i) land 0xC0 <> 0x80 then o.chars <- o.chars + 1
        done;
        if o.chars > limit then too_long o limit;
        o.counted <- n
      end

(* To be called after each part of the text, between two characters. *)
let sync o =
  if Buffer.length o.b - o.counted >= piece then begin
    count o;
    pass_on o
  end

(* The end of the text. Gives it, if it was kept. *)
let finish o =
  count o;
  pass_on o;
  Buffer.contents o.b

(* The comma after a top-level item. With [items] it ends what is counted for
   the item, and isn't counted itself (spec §7.2). *)
let comma o =
  if o.items then begin
    count o;
    Buffer.add_char o.b ',';
    o.counted <- Buffer.length o.b;
    o.chars <- 0;
    o.item <- o.item + 1
  end
  else Buffer.add_char o.b ','

let char o c = Buffer.add_char o.b c

(* [write b s from upto] on parts of [s] that don't cut a character. *)
let in_parts o write s =
  let n = String.length s in
  let rec go from =
    if n - from <= piece then write o.b s from n
    else begin
      let upto = ref (from + piece) in
      while Char.code s.[!upto] land 0xC0 = 0x80 do decr upto done;
      write o.b s from !upto;
      sync o;
      go !upto
    end
  in
  go 0;
  sync o

let text o s =
  if String.length s <= piece then begin
    Buffer.add_string o.b s;
    sync o
  end
  else in_parts o (fun b s from upto -> Buffer.add_substring b s from (upto - from)) s

let quoted o s =
  char o '"';
  in_parts o Escape.add_part s;
  char o '"'

let key o k = if Escape.is_ident k then text o k else quoted o k
let spelling o source = in_parts o Escape.add_spelling source

let bytes o (s : string) =
  Buffer.add_string o.b "x\"";
  let n = String.length s in
  let rec go from =
    let upto = min n (from + piece) in
    Escape.add_hex o.b s from upto;
    sync o;
    if upto < n then go upto
  in
  go 0;
  char o '"'

let spaces o n =
  for _ = 1 to n do Buffer.add_char o.b ' ' done;
  sync o

(* One line of a block string (spec §4, §11): a quote followed by two more is
   escaped, a carriage return is \r, and a space or tab at the end of the line
   is written as an escape. *)
let block_line o line =
  let n = String.length line in
  let last_blank = n > 0 && (line.[n - 1] = ' ' || line.[n - 1] = '\t') in
  let body = if last_blank then n - 1 else n in
  let i = ref 0 in
  while !i < body do
    let next = Escape.run_end Escape.stops line !i (min body (!i + piece)) in
    (* a run that ends at a piece's end may be inside a character: the rest of
       it follows before [sync] *)
    let next = ref next in
    while !next < body && !next > !i && Char.code line.[!next] land 0xC0 = 0x80 do incr next done;
    let next = !next in
    if next > !i then Buffer.add_substring o.b line !i (next - !i);
    i := next;
    if next < body then begin
      let size = Utf8.length_of_lead (Char.code line.[next]) in
      (match line.[next] with
      | '"' ->
          let triple = next + 2 < n && line.[next + 1] = '"' && line.[next + 2] = '"' in
          Buffer.add_string o.b (if triple then "\\\"" else "\"")
      | '\\' -> Buffer.add_string o.b "\\\\"
      | '\r' -> Buffer.add_string o.b "\\r"
      | '\t' -> char o '\t'
      | _ ->
          let cp = Utf8.decode line next in
          if Escape.needs_u cp then Escape.add_u o.b cp else Buffer.add_substring o.b line next size);
      i := next + size
    end;
    sync o
  done;
  if last_blank then Buffer.add_string o.b (if line.[n - 1] = '\t' then "\\t" else "\\u{20}")

(* A string as a block string, its lines indented by [indent] spaces. *)
let block o indent (s : string) =
  Buffer.add_string o.b "\"\"\"\n";
  let n = String.length s in
  let rec lines from =
    let upto = match String.index_from_opt s from '\n' with Some i -> i | None -> n in
    if upto > from then begin
      spaces o indent;
      block_line o (String.sub s from (upto - from))
    end;
    char o '\n';
    sync o;
    if upto < n then lines (upto + 1)
  in
  lines 0;
  spaces o indent;
  Buffer.add_string o.b "\"\"\""
