(* The stream reader (spec §6, §7.2): it is given the input in pieces, and
   gives the top-level values one by one, and the first error, in the order of
   the stream, whatever the pieces are.

   A scanner finds where each item ends: at the next comma outside strings,
   comments and brackets, or at a character that no value goes on after. It
   counts the item's characters on the way; then the parser reads the item's
   text. Of the input, only the text of the item that is still open is held. *)

(* What the scanner is inside of, or what it has just read when the next byte
   decides what that is. *)
type mode =
  | Code
  | Slash  (** a '/', which may start a comment *)
  | Line_comment
  | Block_comment
  | Quote  (** a '"', which starts a string *)
  | Quotes  (** two: an empty string, or the start of a block string *)
  | In_string
  | String_escape
  | Opening  (** on the line of a block string's opening quotes *)
  | Opening_return  (** there, after a carriage return *)
  | Block_string
  | Block_escape
  | Byte_string

type scanner = {
  limits : Limits.t;
  mutable mode : mode;
  mutable word : bool;  (** in code: the byte before is [A-Za-z0-9_] *)
  mutable x : bool;  (** in code: the byte before is an x that starts a word *)
  mutable last : char;  (** in a block comment: the byte before, if '/' or '*' and not used *)
  mutable comments : int;  (** nesting of block comments *)
  mutable quotes : int;  (** in a block string: the quotes just read *)
  closers : Buffer.t;  (** of the open brackets, a byte each *)
  mutable chars : int;  (** characters of the item so far *)
  mutable directive : int;  (** of `#haus` at the start of the stream, the characters just read; -1 once it isn't one *)
}

let scanner limits =
  { limits; mode = Code; word = false; x = false; last = ' '; comments = 0; quotes = 0; closers = Buffer.create 16; chars = 0; directive = 0 }

let next_item sc =
  sc.mode <- Code;
  sc.word <- false;
  sc.x <- false;
  Buffer.clear sc.closers;
  sc.chars <- 0;
  sc.directive <- -1

(* What a scan of a piece ends with: a comma at a place, the place where the
   item ends early, more characters than the limit, or the end of the piece. *)
type found = Comma of int | Ends_early of int | Too_long | Open

(* The bytes that may change something, for the modes with long runs. *)
let table chars = String.init 256 (fun i -> if String.contains chars (Char.chr i) then '\001' else '\000')

let code_stops = table ",{}[]()/\"x"
let line_stops = table "\n"
let comment_stops = table "/*"
let string_stops = table "\"\\\n"
let block_stops = table "\"\\"
let byte_stops = table "\"\n"

let every = String.make 256 '\001'

let stops_of = function
  | Code -> code_stops
  | Line_comment -> line_stops
  | Block_comment -> comment_stops
  | In_string -> string_stops
  | Block_string -> block_stops
  | Byte_string -> byte_stops
  | Slash | Quote | Quotes | String_escape | Opening | Opening_return | Block_escape -> every

exception Found of found

(* Scans [s], whole characters, from [from] to [upto]. *)
let scan sc s from upto =
  let limit = sc.limits.Limits.max_text_length in
  let i = ref from in
  let count n =
    sc.chars <- sc.chars + n;
    if sc.chars > limit then raise_notrace (Found Too_long)
  in
  (* the item ends at the character here, of [n] bytes, which isn't counted *)
  let early n = raise_notrace (Found (Ends_early (!i + n))) in
  let one mode =
    sc.mode <- mode;
    count 1;
    incr i
  in
  let opens closer =
    Buffer.add_char sc.closers closer;
    one Code
  in
  try
    (* a version directive ends the item at its `s`: a later version wrote the rest (spec §6) *)
    while sc.directive >= 0 && !i < upto do
      let c = s.[!i] in
      if c <> "#haus".[sc.directive] then sc.directive <- -1
      else if sc.directive = 4 then early 1
      else begin
        sc.directive <- sc.directive + 1;
        sc.word <- c <> '#';
        one Code
      end
    done;
    while !i < upto do
      let next = Escape.run_end (stops_of sc.mode) s !i upto in
      if next > !i then begin
        sc.word <- Escape.is_word_char s.[next - 1];
        sc.x <- false;
        sc.last <- ' ';
        sc.quotes <- 0;
        count (Utf8.count s !i next);
        i := next
      end
      else
        let c = s.[next] in
        match sc.mode with
        | Code ->
            let word = sc.word and x = sc.x in
            sc.word <- c = 'x';
            sc.x <- c = 'x' && not word;
            (match c with
            | ',' when Buffer.length sc.closers = 0 -> raise_notrace (Found (Comma next))
            | '{' -> opens '}'
            | '[' -> opens ']'
            | '(' -> opens ')'
            | '}' | ']' | ')' ->
                let last = Buffer.length sc.closers - 1 in
                if last < 0 || Buffer.nth sc.closers last <> c then early 1;
                Buffer.truncate sc.closers last;
                one Code
            | '/' -> one Slash
            | '"' -> one (if x then Byte_string else Quote)
            | _ -> one Code)
        | Slash -> (
            match c with
            | '/' -> one Line_comment
            | '*' ->
                sc.comments <- 1;
                sc.last <- ' ';
                one Block_comment
            | _ -> sc.mode <- Code)
        | Line_comment -> one Code
        | Block_comment ->
            let opens = c = '*' && sc.last = '/' and closes = c = '/' && sc.last = '*' in
            if opens then sc.comments <- sc.comments + 1;
            if closes then sc.comments <- sc.comments - 1;
            sc.last <- (if opens || closes then ' ' else c);
            one (if sc.comments = 0 then Code else Block_comment)
        | Quote -> if c = '"' then one Quotes else sc.mode <- In_string
        | Quotes -> if c = '"' then one Opening else sc.mode <- Code
        | In_string -> (
            match c with '\n' -> early 1 | '\\' -> one String_escape | _ -> one Code)
        | String_escape ->
            if c = '\n' then early 1;
            sc.mode <- In_string;
            count 1;
            i := next + Utf8.length_of_lead (Char.code c)
        | Byte_string -> if c = '\n' then early 1 else one Code
        | Opening -> (
            match c with
            | ' ' | '\t' -> one Opening
            | '\n' ->
                sc.quotes <- 0;
                one Block_string
            | '\r' ->
                (* the item ends here if no line feed follows *)
                sc.mode <- Opening_return;
                incr i
            | _ -> early (Utf8.length_of_lead (Char.code c)))
        | Opening_return ->
            if c <> '\n' then early 0;
            count 1;
            sc.quotes <- 0;
            one Block_string
        | Block_string ->
            if c = '\\' then begin
              sc.quotes <- 0;
              one Block_escape
            end
            else begin
              sc.quotes <- sc.quotes + 1;
              one (if sc.quotes = 3 then Code else Block_string)
            end
        | Block_escape ->
            sc.mode <- Block_string;
            count 1;
            i := next + Utf8.length_of_lead (Char.code c)
    done;
    Open
  with Found f -> f

(* ── the reader ── *)

(* The held text of the open item is copied into blocks of this many bytes. *)
let block_size = 64 * 1024

type t = {
  strict : bool;
  sc : scanner;
  mutable full : Bytes.t list;  (** the full blocks of the open item, the last one first *)
  mutable block : Bytes.t;
  mutable fill : int;  (** the bytes in [block] *)
  mutable tail : string;  (** at most 3 bytes: a character whose end hasn't arrived *)
  mutable started : bool;  (** the first character of the stream has arrived *)
  mutable first : bool;  (** the open item is the first of the stream *)
  mutable line : int;  (** where the open item starts *)
  mutable col : int;
  mutable failed : Error.t option;
  mutable finished : bool;
}

let create ?(limits = Limits.default) ?(strict = false) () =
  {
    strict;
    sc = scanner limits;
    full = [];
    block = Bytes.empty;
    fill = 0;
    tail = "";
    started = false;
    first = true;
    line = 1;
    col = 1;
    failed = None;
    finished = false;
  }

let fail r e =
  r.failed <- Some e;
  (* nothing is read any more *)
  r.full <- [];
  r.block <- Bytes.empty;
  r.fill <- 0;
  raise (Error.Haus_error e)

let fail_at r code line col message = fail r { code; message; place = At (line, col) }
let holds r = r.fill > 0 || r.full <> []

let hold r s from upto =
  let from = ref from in
  while !from < upto do
    if r.fill = Bytes.length r.block then begin
      if r.fill > 0 then r.full <- r.block :: r.full;
      r.block <- Bytes.create block_size;
      r.fill <- 0
    end;
    let n = min (upto - !from) (block_size - r.fill) in
    Bytes.blit_string s !from r.block r.fill n;
    r.fill <- r.fill + n;
    from := !from + n
  done

(* What is held of the open item, and then [s] from [from] to [upto]. *)
let joined r s from upto =
  let blocks = List.rev (String.sub s from (upto - from) :: Bytes.sub_string r.block 0 r.fill :: List.map Bytes.unsafe_to_string r.full) in
  r.full <- [];
  r.fill <- 0;
  String.concat "" blocks

(* Parses the open item, whose text ends at [upto] of [s]: its value, if there
   is one, and whether a comma came after it. *)
let parse r s from upto =
  let s, from, upto =
    if holds r then
      let text = joined r s from upto in
      (text, 0, String.length text)
    else (s, from, upto)
  in
  let st = Parser.make ~line:r.line ~col:r.col ~pos:from ~stop:upto r.sc.limits s in
  match
    if r.first then Parser.start ~bom:false st;
    Parser.Values.item st
  with
  | exception Error.Haus_error e -> fail r e
  | item ->
      r.line <- st.line;
      r.col <- st.col;
      r.first <- false;
      next_item r.sc;
      item

(* Reads [s], whole characters from [from] on. [bad]: what follows [upto] is
   no UTF-8. *)
let rec read r s from upto ~bad each =
  match scan r.sc s from upto with
  | Comma i ->
      let v, _ = parse r s from (i + 1) in
      Option.iter each v;
      read r s (i + 1) upto ~bad each
  | Ends_early i ->
      let line = r.line and col = r.col in
      ignore (parse r s from i);
      (* the parser finds a mistake at every such place *)
      fail_at r "unexpected-closer" line col "a value that can't go on"
  | Too_long -> (
      try Parser.too_long r.line r.col r.sc.limits "a value of the stream" with Error.Haus_error e -> fail r e)
  | Open when bad && r.sc.mode = Opening_return ->
      ignore (parse r s from upto);
      fail_at r "invalid-utf8" r.line r.col "the input is not valid UTF-8"
  | Open when bad ->
      let text = joined r s from upto in
      let l, c = Utf8.position text (String.length text) in
      fail_at r "invalid-utf8" (r.line + l - 1) (if l = 1 then r.col + c - 1 else c) "the input is not valid UTF-8"
  | Open -> hold r s from upto

(* Where the whole characters of [s] end, and whether what follows is no
   UTF-8, however it goes on. *)
let whole_characters s ~last =
  let n = String.length s in
  let rec go i =
    let i = Utf8.ascii_end s i n in
    if i >= n then (n, false)
    else match Utf8.check s i n with Valid k -> go (i + k) | Incomplete when not last -> (i, false) | Invalid | Incomplete -> (i, true)
  in
  go 0

let take r s ~last each =
  let s = if r.tail = "" then s else r.tail ^ s in
  let upto, bad = whole_characters s ~last in
  r.tail <- (if bad then "" else String.sub s upto (String.length s - upto));
  let from =
    if r.started || upto = 0 then 0
    else begin
      r.started <- true;
      if Utf8.has_bom s 0 upto then begin
        r.col <- 2;
        3
      end
      else 0
    end
  in
  if bad || upto > from then
    try read r s from upto ~bad each
    with e ->
      (* an exception of [each]: what follows its value in [s] is lost *)
      if r.failed = None then r.finished <- true;
      raise e

let check r = Option.iter (fun e -> raise (Error.Haus_error e)) r.failed

(* Gives [each] the values that [piece] completes, in order, each before the
   next is parsed; then raises the first error, if there is one. Every later
   call raises it again. An exception that [each] raises ends the reading. *)
let push r piece each =
  if r.finished then invalid_arg "Stream.push after Stream.finish";
  check r;
  take r piece ~last:false each

(* The end of the stream: the value after the last comma, if there is one. *)
let finish r each =
  check r;
  if not r.finished then begin
    r.finished <- true;
    take r "" ~last:true each;
    if holds r then
      match parse r "" 0 0 with
      | Some _, _ when r.strict ->
          fail_at r "stream-truncated" r.line r.col
            "the stream ends without a comma after its last value, which may be cut off"
      | v, _ -> Option.iter each v
  end

(* Checks a text given whole that is to be parsed as a stream: the limit
   applies to each of its items. *)
let check_text (limits : Limits.t) s =
  let upto, bad = whole_characters s ~last:true in
  let sc = scanner limits in
  let rec go from =
    match scan sc s from upto with
    | Comma i ->
        next_item sc;
        go (i + 1)
    | Too_long ->
        let line, col = Utf8.position s from in
        Parser.too_long line col limits "a value of the stream"
    | Ends_early _ | Open -> ()
  in
  go (if Utf8.has_bom s 0 upto then 3 else 0);
  if bad then Parser.invalid_utf8 s upto

(* The values of a stream whose text comes in [pieces], each read when the
   values before it are taken. Taking the next value raises the first error of
   the stream, or what [pieces] raises, after the values before it. *)
let values ?limits ?strict (pieces : string Seq.t) : Value.t Seq.t =
  let r = create ?limits ?strict () in
  let ready = Queue.create () in
  let pieces = ref pieces and failed = ref None in
  let each v = Queue.add v ready in
  let attempt f = try f () with Error.Haus_error _ as e -> failed := Some e in
  let rec next () =
    match (Queue.take_opt ready, !failed) with
    | Some v, _ -> Seq.Cons (v, next)
    | None, Some e -> raise e
    | None, None ->
        if r.finished then Seq.Nil
        else begin
          (match !pieces () with
          | Seq.Nil -> attempt (fun () -> finish r each)
          | Seq.Cons (piece, rest) ->
              pieces := rest;
              attempt (fun () -> push r piece each));
          next ()
        end
  in
  next

(* The text of a channel in pieces, for [values]. A read waits only for the
   first byte. *)
let pieces_of_channel channel : string Seq.t =
  let buffer = Bytes.create block_size in
  let rec next () =
    match input channel buffer 0 block_size with 0 -> Seq.Nil | n -> Seq.Cons (Bytes.sub_string buffer 0 n, next)
  in
  next

(* A text in pieces, for [values]. *)
let pieces_of_string text : string Seq.t =
  let rec from at () =
    if at >= String.length text then Seq.Nil
    else
      let n = min block_size (String.length text - at) in
      Seq.Cons (String.sub text at n, from (at + n))
  in
  from 0
