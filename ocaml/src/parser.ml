(* The parser of haus text (grammar.ebnf, spec §1–§8). What it builds is a
   [Builder]'s: values, or a syntax tree. *)

open Cst

type st = {
  s : string;
  mutable pos : int;
  stop : int;
  mutable line : int;
  mutable col : int;
  lim : Limits.t;
  hex_limit : int Lazy.t;
  keep : bool;  (** keep comments and line breaks (for the pretty layout) *)
  spell : bool;  (** keep the spelling of scalars (for the formatter) *)
}

let make ?(keep = false) ?(spell = false) ?(line = 1) ?(col = 1) ?(pos = 0) ?stop lim s =
  let stop = match stop with Some e -> e | None -> String.length s in
  { s; pos; stop; line; col; lim; hex_limit = lazy (Limits.hex_digits lim); keep; spell }

(* The spelling of a scalar whose text started at [from]. *)
let source st from = if st.spell then Source (String.sub st.s from (st.pos - from)) else Generated

let fail_at code line col msg = Error.raise_at code line col msg
let fail st code msg = fail_at code st.line st.col msg
let eof st = st.pos >= st.stop
let peek st = String.unsafe_get st.s st.pos
let byte_at st i = if i < st.stop then Char.code (String.unsafe_get st.s i) else -1

(* Advance over one ASCII character that isn't a line feed. *)
let adv1 st =
  st.pos <- st.pos + 1;
  st.col <- st.col + 1

(* Advance over one character. *)
let adv st =
  let c = Char.code (String.unsafe_get st.s st.pos) in
  if c = 10 then begin
    st.pos <- st.pos + 1;
    st.line <- st.line + 1;
    st.col <- 1
  end
  else begin
    st.pos <- st.pos + Utf8.length_of_lead c;
    st.col <- st.col + 1
  end

let cp st = Utf8.decode st.s st.pos

(* What a character is called in a message. *)
let describe st =
  if eof st then "the end of the input"
  else
    let c = cp st in
    if Utf8.is_control c || Utf8.is_bidi c || Utf8.is_separator c || c = 0xFEFF then
      Printf.sprintf "U+%04X" c
    else "'" ^ Error.quote (String.sub st.s st.pos (Utf8.length_of_lead (Char.code (peek st)))) ^ "'"

let is_ident_char = Escape.is_word_char

(* ── whitespace and comments ── *)

let comment_text st p =
  let raw = if st.keep then String.sub st.s p (st.pos - p) else "" in
  if String.contains raw '\r' then begin
    let b = Buffer.create (String.length raw) in
    String.iteri
      (fun i c -> if not (c = '\r' && i + 1 < String.length raw && raw.[i + 1] = '\n') then Buffer.add_char b c)
      raw;
    Buffer.contents b
  end
  else raw

(* What a raw character that is `control-character` is called in a message. *)
let control_name c = Printf.sprintf (if Utf8.is_separator c then "raw line or paragraph separator U+%04X" else "raw control character U+%04X") c

(* A character inside a comment other than a line break: control, line
   separator and bidi characters are refused. *)
let comment_char st =
  let c = cp st in
  if c = 9 then adv1 st
  else if Utf8.is_control c || Utf8.is_separator c then fail st "control-character" (control_name c ^ " in a comment")
  else if Utf8.is_bidi c then fail st "bidi-control" (Printf.sprintf "raw bidirectional control U+%04X in a comment" c)
  else adv st

let line_comment st =
  let p = st.pos in
  adv1 st;
  adv1 st;
  let rec go () =
    if not (eof st) then
      match peek st with
      | '\n' -> ()
      | '\r' ->
          if byte_at st (st.pos + 1) = 10 then ()
          else fail st "lone-carriage-return" "a carriage return not followed by a line feed"
      | _ ->
          comment_char st;
          go ()
  in
  go ();
  comment_text st p

let block_comment st =
  let p = st.pos and l = st.line and c = st.col in
  adv1 st;
  adv1 st;
  let rec go depth =
    if eof st then fail_at "unterminated-comment" l c "a block comment that is never closed"
    else
      match peek st with
      | '/' when byte_at st (st.pos + 1) = 42 ->
          adv1 st;
          adv1 st;
          go (depth + 1)
      | '*' when byte_at st (st.pos + 1) = 47 ->
          adv1 st;
          adv1 st;
          if depth > 1 then go (depth - 1)
      | '\n' ->
          adv st;
          go depth
      | '\r' ->
          if byte_at st (st.pos + 1) = 10 then (adv1 st; go depth)
          else fail st "lone-carriage-return" "a carriage return not followed by a line feed"
      | _ ->
          comment_char st;
          go depth
  in
  go 1;
  comment_text st p

let trivia st =
  let acc = ref [] in
  let rec go () =
    if not (eof st) then
      match peek st with
      | ' ' | '\t' ->
          adv1 st;
          go ()
      | '\n' ->
          adv st;
          if st.keep then acc := Nl :: !acc;
          go ()
      | '\r' ->
          if byte_at st (st.pos + 1) = 10 then begin
            adv1 st;
            adv st;
            if st.keep then acc := Nl :: !acc;
            go ()
          end
          else fail st "lone-carriage-return" "a carriage return not followed by a line feed"
      | '/' -> (
          match byte_at st (st.pos + 1) with
          | 47 ->
              let t = line_comment st in
              if st.keep then acc := Comment t :: !acc;
              go ()
          | 42 ->
              let t = block_comment st in
              if st.keep then acc := Comment t :: !acc;
              go ()
          | _ -> fail st "stray-slash" "a '/' that starts no comment")
      | _ -> ()
  in
  go ();
  List.rev !acc

(* Whitespace and comments; with [keep], the line breaks and comments read. *)
let[@inline] ws st =
  if eof st then [] else match peek st with ' ' | '\t' | '\n' | '\r' | '/' -> trivia st | _ -> []

(* ── strings ── *)

let hex_value c =
  match c with
  | '0' .. '9' -> Char.code c - 48
  | 'a' .. 'f' -> Char.code c - 87
  | 'A' .. 'F' -> Char.code c - 55
  | _ -> -1

(* An escape at the backslash (spec §4), added to [b]; [line_end] is where
   the current line ends (an escape never crosses it). *)
let escape st b line_end =
  let l = st.line and c = st.col in
  adv1 st;
  if st.pos >= line_end then fail_at "invalid-escape" l c "a backslash at the end of the line or input"
  else
    match peek st with
    | '"' -> adv1 st; Buffer.add_char b '"'
    | '\\' -> adv1 st; Buffer.add_char b '\\'
    | 'n' -> adv1 st; Buffer.add_char b '\n'
    | 'r' -> adv1 st; Buffer.add_char b '\r'
    | 't' -> adv1 st; Buffer.add_char b '\t'
    | 'u' ->
        let bad () = fail_at "invalid-unicode-escape" l c "a \\u escape is \\u{ and 1 to 6 hex digits }, a Unicode scalar value" in
        adv1 st;
        if st.pos >= line_end || peek st <> '{' then bad ();
        adv1 st;
        let v = ref 0 and n = ref 0 in
        while st.pos < line_end && hex_value (peek st) >= 0 && !n < 7 do
          v := (!v * 16) + hex_value (peek st);
          incr n;
          adv1 st
        done;
        if !n = 0 || !n > 6 || st.pos >= line_end || peek st <> '}' then bad ();
        if !v > 0x10FFFF || (!v >= 0xD800 && !v <= 0xDFFF) then bad ();
        adv1 st;
        Utf8.add b !v
    | _ -> fail_at "invalid-escape" l c "an unknown escape"

(* Goes past the characters before [stop] that no string looks at closer:
   those that [Escape.stops] doesn't have. *)
let plain_run st stop =
  let from = st.pos in
  let ascii = Escape.plain_words_end st.s from stop in
  let upto = Escape.run_end Escape.stops st.s ascii stop in
  st.pos <- upto;
  st.col <- st.col + (ascii - from) + Utf8.count st.s ascii upto;
  from

(* A character in a [what] that [Escape.stops] has, other than quotes,
   backslashes and line feeds: refused if it is a control, line separator
   or bidi character. *)
let checked_char st b what =
  let x = cp st in
  if Utf8.is_control x || Utf8.is_separator x then fail st "control-character" (control_name x ^ " in " ^ what)
  else if Utf8.is_bidi x then
    fail st "bidi-control" (Printf.sprintf "raw bidirectional control U+%04X in %s" x what);
  Buffer.add_substring b st.s st.pos (Utf8.length_of_lead (Char.code (peek st)));
  adv st

(* A "…" string at its opening quote. *)
let basic_string st =
  let l = st.line and c = st.col in
  adv1 st;
  let from = plain_run st st.stop in
  if (not (eof st)) && peek st = '"' then begin
    adv1 st;
    String.sub st.s from (st.pos - 1 - from)
  end
  else begin
    let b = Buffer.create (2 * (st.pos - from + 8)) in
    Buffer.add_substring b st.s from (st.pos - from);
    let rec go () =
      if eof st then fail_at "unterminated-string" l c "a string with no closing quote"
      else
        match peek st with
        | '"' -> adv1 st
        | '\\' ->
            escape st b st.stop;
            run ()
        | '\n' -> fail st "string-line-break" "a raw line break in a string: write \\n, or use a block string"
        | _ ->
            checked_char st b "a string";
            run ()
    and run () =
      let from = plain_run st st.stop in
      Buffer.add_substring b st.s from (st.pos - from);
      go ()
    in
    go ();
    Buffer.contents b
  end

let is_triple st = byte_at st (st.pos + 1) = 34 && byte_at st (st.pos + 2) = 34

(* A block string at its opening quotes (spec §4). *)
let block_string st =
  let l = st.line and c = st.col in
  adv1 st; adv1 st; adv1 st;
  while (not (eof st)) && (peek st = ' ' || peek st = '\t') do adv1 st done;
  if eof st then fail st "block-string-opening" "a block string's content starts on the line after its opening quotes";
  (match peek st with
  | '\n' -> adv st
  | '\r' when byte_at st (st.pos + 1) = 10 -> adv1 st; adv st
  | _ -> fail st "block-string-opening" "text after a block string's opening quotes");
  let content = st.pos and content_line = st.line in
  (* 1. the closing quotes: the first three unescaped quotes *)
  let rec find i =
    if i >= st.stop then None
    else
      match String.unsafe_get st.s i with
      | '\\' -> find (i + 2)
      | '"' when byte_at st (i + 1) = 34 && byte_at st (i + 2) = 34 -> Some i
      | _ -> find (i + 1)
  in
  let close = match find content with Some i -> i | None -> fail_at "unterminated-block-string" l c "a block string with no closing quotes" in
  let line_start = match String.rindex_from_opt st.s (close - 1) '\n' with Some j when j >= content - 1 -> j + 1 | _ -> content in
  let indent = String.sub st.s line_start (close - line_start) in
  if not (String.for_all (fun ch -> ch = ' ' || ch = '\t') indent) then begin
    let ln, col = Utf8.position (String.sub st.s content (close - content)) (close - content) in
    fail_at "block-string-closing" (content_line + ln - 1) (if ln = 1 then col else col) "text before a block string's closing quotes on their line"
  end;
  (* 2. the content lines, [content, line_start) *)
  let b = Buffer.create 64 in
  let first = ref true in
  let ilen = String.length indent in
  while st.pos < line_start do
    let eol = String.index_from st.s st.pos '\n' in
    let line_end = if eol > st.pos && st.s.[eol - 1] = '\r' then eol - 1 else eol in
    if not !first then Buffer.add_char b '\n';
    first := false;
    let starts = line_end - st.pos >= ilen && String.sub st.s st.pos ilen = indent in
    if starts then for _ = 1 to ilen do adv1 st done
    else begin
      let rec blank i = i >= line_end || ((st.s.[i] = ' ' || st.s.[i] = '\t') && blank (i + 1)) in
      if blank st.pos then (while st.pos < line_end do adv1 st done)
      else fail st "block-string-indent" "a block string line indented less than its closing quotes"
    end;
    while st.pos < line_end do
      let from = plain_run st line_end in
      Buffer.add_substring b st.s from (st.pos - from);
      if st.pos < line_end then
        match peek st with
        | '\\' -> escape st b line_end
        | ('\t' | '"') as ch -> Buffer.add_char b ch; adv1 st
        | _ -> checked_char st b "a block string"
    done;
    (* the line break *)
    if line_end < eol then adv1 st;
    adv st
  done;
  (* the closing line *)
  while st.pos < close do adv1 st done;
  adv1 st; adv1 st; adv1 st;
  Buffer.contents b

(* ── byte strings ── *)

let bytes st =
  let l = st.line and c = st.col in
  adv1 st;
  adv1 st;
  let b = Buffer.create 16 in
  let rec go () =
    while (not (eof st)) && (peek st = ' ' || peek st = '\t') do adv1 st done;
    if eof st then fail_at "unterminated-bytes" l c "a byte string with no closing quote"
    else
      match peek st with
      | '"' -> adv1 st
      | ch when hex_value ch >= 0 ->
          let dl = st.line and dc = st.col in
          adv1 st;
          if eof st then fail_at "unterminated-bytes" l c "a byte string with no closing quote"
          else if hex_value (peek st) < 0 then fail_at "bytes-odd-digits" dl dc "a byte with one hex digit: write two per byte"
          else begin
            Buffer.add_char b (Char.chr ((hex_value ch * 16) + hex_value (peek st)));
            adv1 st;
            go ()
          end
      | _ -> fail st "bytes-not-hex" ("a byte string holds " ^ describe st ^ ": only hex digits, spaces and tabs")
  in
  go ();
  Buffer.contents b

(* ── numbers, words ── *)

(* A literal of [len] characters that ends at [stop], within the limits. *)
let number_ends st len stop =
  if len > st.lim.max_number_length then
    fail st "number-too-long" (Printf.sprintf "a number literal longer than %d characters" st.lim.max_number_length);
  st.pos <- stop;
  st.col <- st.col + len

let number st =
  let p = st.pos in
  let stop = Number.plain_end st.s p st.stop in
  if stop >= 0 then begin
    number_ends st (stop - p) stop;
    Value.Unsafe.number (String.sub st.s p (stop - p))
  end
  else
    match Number.scan st.s p st.stop with
    | None -> fail st "invalid-number" "not a number literal"
    | Some lit ->
        let l = st.line and c = st.col in
        number_ends st (lit.stop - p) lit.stop;
        if lit.hex_digits > 0 && lit.hex_digits > Lazy.force st.hex_limit then
          fail_at "number-too-long" l c (Printf.sprintf "a hex literal with more than %d hex digits" (Lazy.force st.hex_limit));
        if Number.exponent_exceeds lit.exponent st.lim.max_exponent then
          fail_at "exponent-too-large" l c (Printf.sprintf "an exponent larger than %d" st.lim.max_exponent);
        (* converted (a hex or binary literal) only now, within its limits *)
        Value.Unsafe.number (Lazy.force lit.normalized)

let word st =
  let p = st.pos in
  let upto = Escape.word_end st.s p st.stop in
  st.pos <- upto;
  st.col <- st.col + (upto - p);
  String.sub st.s p (upto - p)

(* ── values ── *)

let open_level st depth =
  if depth + 1 > st.lim.Limits.max_depth then
    fail st "nesting-too-deep" (Printf.sprintf "nested deeper than %d levels" st.lim.max_depth)

(* What the parser builds of the parts of a text. The trivia are empty unless
   the parser keeps them, and a spelling is [Generated] unless it keeps those. *)
module type Builder = sig
  type node

  (* an entry of an array, an argument list or a file *)
  type item
  type field
  type fields

  val scalar : Value.t -> spelling -> node
  val tag : string -> node
  val is_bare_tag : node -> bool
  val item : node -> trivia list -> item
  val array : trivia list -> item list -> node
  val args : string -> trivia list -> item list -> node

  (* its key, the trivia around its colon, its value and the trivia after it *)
  val field : string -> trivia list -> trivia list -> node -> trivia list -> field

  (* the trivia before them, the characters of their keys in the canonical form, and them *)
  val fields : trivia list -> int -> field list -> fields

  val record : fields -> node
  val payload : string -> fields -> node
end

module Make (B : Builder) = struct
  (* After a value where a comma or a closer belongs. *)
  let after_value st prev =
    match peek st with
    | ')' | ']' | '}' -> fail st "unexpected-closer" ("a closing bracket that doesn't fit: " ^ describe st)
    | ('(' | '{') when B.is_bare_tag prev ->
        fail st "payload-newline" "a payload must start on its tag's line (or a comma is missing)"
    | _ -> fail st "missing-comma" ("expected ',' between values, found " ^ describe st)

  let rec value st depth : B.node =
    match peek st with
    | '{' -> B.record (record st depth)
    | '[' -> array st depth
    | '"' ->
        if is_triple st then
          let v = block_string st in
          B.scalar (Value.Unsafe.string v) Block
        else
          let from = st.pos in
          let v = basic_string st in
          B.scalar (Value.Unsafe.string v) (source st from)
    | 'x' when byte_at st (st.pos + 1) = 34 ->
        let from = st.pos in
        let v = bytes st in
        B.scalar (Value.Unsafe.bytes v) (source st from)
    | '-' | '0' .. '9' ->
        let from = st.pos in
        let v = number st in
        B.scalar v (source st from)
    | '+' | '.' -> fail st "invalid-number" "a number starts with a digit or '-'"
    | 'A' .. 'Z' -> variant st depth
    | 'a' .. 'z' | '_' -> (
        let l = st.line and c = st.col in
        match word st with
        | "null" -> fail_at "null-literal" l c "haus has no null: write None (with a Maybe type), or leave the field out"
        | "true" | "false" -> fail_at "boolean-literal" l c "booleans are the tags True and False"
        | w -> fail_at "bare-identifier" l c ("a lowercase word where a value should be: " ^ Error.quote w))
    | _ -> fail st "expected-value" ("expected a value, found " ^ describe st)

  (* Entries up to [closer], after the opening bracket and its trivia. *)
  and entries st depth closer ol oc =
    let rec go acc =
      if eof st then fail_at "unclosed-bracket" ol oc "a bracket that is never closed"
      else if peek st = closer then (adv1 st; List.rev acc)
      else begin
        let v = value st depth in
        let t1 = ws st in
        if eof st then fail_at "unclosed-bracket" ol oc "a bracket that is never closed"
        else if peek st = closer then (adv1 st; List.rev (B.item v t1 :: acc))
        else if peek st = ',' then begin
          adv1 st;
          let t2 = ws st in
          go (B.item v (if st.keep then t1 @ (Comma :: t2) else []) :: acc)
        end
        else after_value st v
      end
    in
    go []

  and array st depth =
    let l = st.line and c = st.col in
    open_level st depth;
    adv1 st;
    let lead = ws st in
    let items = entries st (depth + 1) ']' l c in
    B.array lead items

  and key st seen =
    let l = st.line and c = st.col in
    let k =
      match peek st with
      | '"' ->
          if is_triple st then fail st "block-string-key" "a block string can't be a record key";
          basic_string st
      | 'a' .. 'z' | '_' -> word st
      | 'A' .. 'Z' -> fail st "uppercase-key" "a key starts with a lowercase letter or '_': quote it, or it's a tag"
      | _ -> fail st "expected-key" ("expected a key, found " ^ describe st)
    in
    if not (Keys.add seen k) then fail_at "duplicate-key" l c ("the key " ^ Error.quote k ^ " twice");
    k

  and record st depth =
    let l = st.line and c = st.col in
    open_level st depth;
    adv1 st;
    let flead = ws st in
    let seen = Keys.create () in
    let keys = ref 0 in
    let rec go acc =
      if eof st then fail_at "unclosed-bracket" l c "a bracket that is never closed"
      else if peek st = '}' then (adv1 st; List.rev acc)
      else begin
        let quoted = peek st = '"' in
        let k = key st seen in
        keys := !keys + if quoted then Escape.key_length k else String.length k;
        let before_colon = ws st in
        if eof st || peek st <> ':' then fail st "missing-colon" ("expected ':' after a key, found " ^ describe st);
        adv1 st;
        let after_colon = ws st in
        if eof st then fail st "expected-value" "expected a value, found the end of the input";
        let v = value st (depth + 1) in
        let t1 = ws st in
        if eof st then fail_at "unclosed-bracket" l c "a bracket that is never closed"
        else if peek st = '}' then (adv1 st; List.rev (B.field k before_colon after_colon v t1 :: acc))
        else if peek st = ',' then begin
          adv1 st;
          let t2 = ws st in
          go (B.field k before_colon after_colon v (if st.keep then t1 @ (Comma :: t2) else []) :: acc)
        end
        else after_value st v
      end
    in
    let fields = go [] in
    B.fields flead !keys fields

  and variant st depth =
    let t = word st in
    let save_pos = st.pos and save_col = st.col in
    while (not (eof st)) && (peek st = ' ' || peek st = '\t') do adv1 st done;
    if (not (eof st)) && peek st = '(' then begin
      let pl = st.line and pc = st.col in
      open_level st depth;
      adv1 st;
      let lead = ws st in
      if (not (eof st)) && peek st = ')' then fail_at "empty-payload" pl pc "empty parentheses after a tag: write the tag alone";
      let items = entries st (depth + 1) ')' pl pc in
      B.args t lead items
    end
    else if (not (eof st)) && peek st = '{' then B.payload t (record st depth)
    else begin
      st.pos <- save_pos;
      st.col <- save_col;
      B.tag t
    end

  (* One top-level item of a stream: [ws] [value ws] then a comma or the end.
     Returns the value, if any, and whether a comma ended it. *)
  let item st =
    let _ = ws st in
    if eof st then (None, false)
    else begin
      let v = value st 0 in
      let _ = ws st in
      if eof st then (Some v, false)
      else if peek st = ',' then (adv1 st; (Some v, true))
      else after_value st v
    end

  (* The rest of a text, a file's items: the trivia before them, and them. *)
  let items st =
    let lead = ws st in
    let rec go acc =
      if eof st then List.rev acc
      else begin
        let v = value st 0 in
        let t1 = ws st in
        if eof st then List.rev (B.item v t1 :: acc)
        else if peek st = ',' then begin
          adv1 st;
          let t2 = ws st in
          go (B.item v (if st.keep then t1 @ (Comma :: t2) else []) :: acc)
        end
        else after_value st v
      end
    in
    let items = go [] in
    (lead, items)
end

module Values = Make (struct
  type node = Value.t
  type item = Value.t
  type field = string * Value.t
  type fields = Value.t

  let scalar v _ = v
  let tag t = Value.Unsafe.variant t []
  let is_bare_tag : node -> bool = function Variant (_, [], _) -> true | _ -> false
  let item v _ = v
  let array _ xs = Value.Unsafe.array xs
  let args t _ xs = Value.Unsafe.variant t xs
  let field k _ _ v _ = (k, v)
  let fields _ keys fs = Value.Unsafe.parsed_record ~keys fs
  let record r = r
  let payload t r = Value.Unsafe.variant t [ r ]
end)

module Tree = Make (struct
  type node = Cst.node
  type item = node * trivia list
  type field = Cst.field * trivia list
  type fields = Cst.fields

  let scalar v spelling = Scalar (v, spelling)
  let tag t = Tag t
  let is_bare_tag = function Tag _ -> true | _ -> false
  let item v gap = (v, gap)
  let array lead items = Arr { lead; items }
  let args t lead items = Args (t, { lead; items })
  let field key before_colon after_colon value gap = ({ key; before_colon; after_colon; value }, gap)
  let fields flead _ fields = { flead; fields }
  let record f = Rec f
  let payload t f = Payload (t, f)
end)

(* ── files ── *)

(* The start of a file: a byte order mark, and the version directive (spec §10). *)
let start ?(bom = true) st =
  if bom && Utf8.has_bom st.s st.pos st.stop then begin
    st.pos <- st.pos + 3;
    st.col <- st.col + 1
  end;
  if (not (eof st)) && peek st = '#' && st.pos + 5 <= st.stop && String.sub st.s (st.pos + 1) 4 = "haus" then
    fail st "version-directive" "this file starts with #haus: it needs a newer version of haus"

let invalid_utf8 s i =
  let l, c = Utf8.position s i in
  fail_at "invalid-utf8" l c "the input is not valid UTF-8"

let check_utf8 s = Option.iter (invalid_utf8 s) (Utf8.first_invalid s)

let too_long line column (limits : Limits.t) what =
  fail_at "text-too-long" line column (Printf.sprintf "%s of more than %d characters, the text limit" what limits.max_text_length)

(* Checks a text given whole before it is parsed (spec §4, §7.2): its
   characters up to the first byte that isn't UTF-8 are counted, without a
   byte order mark, and then that byte is an error. *)
let check_text (limits : Limits.t) s =
  let bad = Utf8.first_invalid s in
  let upto = Option.value bad ~default:(String.length s) in
  let from = if Utf8.has_bom s 0 upto then 3 else 0 in
  if upto - from > limits.max_text_length && Utf8.count s from upto > limits.max_text_length then
    too_long 1 (if from > 0 then 2 else 1) limits "a text";
  Option.iter (invalid_utf8 s) bad

(* The whole text as a file: its syntax tree. [checked]: the caller has
   checked its length and its bytes. *)
let document ?(limits = Limits.default) ?(keep = true) ?(spell = true) ?(checked = false) (s : string) : items =
  if not checked then check_text limits s;
  let st = make ~keep ~spell limits s in
  start st;
  let lead, items = Tree.items st in
  { lead; items }

(* Every value of the text (as `parseAll`). *)
let parse_all ?(limits = Limits.default) s =
  check_text limits s;
  let st = make limits s in
  start st;
  snd (Values.items st)

(* The one value of a single document (as `parse`, spec §6). *)
let parse ?limits s =
  match parse_all ?limits s with
  | [ v ] -> v
  | _ ->
      let l, c = Utf8.position s (String.length s) in
      fail_at "not-one-value" l c "expected exactly one value"
