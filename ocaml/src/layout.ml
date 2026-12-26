open Cst
module O = Output

type style = Pretty | Compact | Minimised
type options = { indent : int; width : int; stream : bool }

let default_options = { indent = 2; width = 80; stream = false }
let max_indent = 16

let options ?(indent = 2) ?(width = 80) ?(stream = false) () =
  if indent < 0 then invalid_arg "Layout.options: a negative indent";
  if indent > max_indent then invalid_arg (Printf.sprintf "Layout.options: an indent above %d" max_indent);
  if width < 0 then invalid_arg "Layout.options: a negative width";
  { indent; width; stream }

(* A node to look at: one level of a value built in code, and Tag({ … }) as
   Tag { … }, the comments in its parentheses moved into the braces (spec
   §11). *)
let look n =
  match expand n with
  | Args (t, { lead; items = [ (Rec f, g) ] }) ->
      let fields =
        match List.rev f.fields with
        | [] -> f.fields
        | (last, gl) :: rest -> List.rev ((last, gl @ g) :: rest)
      in
      let flead = if f.fields = [] then lead @ f.flead @ g else lead @ f.flead in
      Payload (t, { flead; fields })
  | n -> n

let scalar o (v : Value.t) spelling =
  match (spelling, v) with
  | Source s, String _ -> O.spelling o s
  | Source s, _ -> O.text o s
  | _, String s -> O.quoted o s
  | _, Bytes s -> O.bytes o s
  | _, Number n -> O.text o n
  | _, (Array _ | Record _ | Variant _) -> ()

(* ── single-line layouts ── *)

let rec inline_value ~min o (v : Value.t) =
  match v with
  | Number _ | String _ | Bytes _ -> scalar o v Generated
  | Array (xs, _) ->
      O.char o '[';
      inline_values ~min o xs;
      O.char o ']'
  | Record (fs, _) -> inline_fields ~min o fs
  | Variant (t, [], _) -> O.text o t
  | Variant (t, [ Record (fs, _) ], _) ->
      O.text o t;
      if not min then O.char o ' ';
      inline_fields ~min o fs
  | Variant (t, args, _) ->
      O.text o t;
      O.char o '(';
      inline_values ~min o args;
      O.char o ')'

and separator ~min o =
  O.char o ',';
  if not min then O.char o ' '

and inline_values ~min o = function
  | [] -> ()
  | [ x ] -> inline_value ~min o x
  | x :: rest ->
      inline_value ~min o x;
      separator ~min o;
      inline_values ~min o rest

and inline_fields ~min o = function
  | [] -> O.text o "{}"
  | first :: rest ->
      let field (k, x) =
        O.key o k;
        O.char o ':';
        if not min then O.char o ' ';
        inline_value ~min o x
      in
      O.char o '{';
      if not min then O.char o ' ';
      field first;
      List.iter
        (fun f ->
          separator ~min o;
          field f)
        rest;
      if not min then O.char o ' ';
      O.char o '}'

let rec inline ~min o n =
  let list xs =
    List.iteri
      (fun i (x, _) ->
        if i > 0 then O.text o (if min then "," else ", ");
        inline ~min o x)
      xs
  in
  match (match n with Built _ -> n | _ -> look n) with
  | Built v -> inline_value ~min o v
  | Scalar (v, s) -> scalar o v s
  | Arr { items; _ } ->
      O.char o '[';
      list items;
      O.char o ']'
  | Rec f -> inline_record ~min o f
  | Tag t -> O.text o t
  | Payload (t, f) ->
      O.text o t;
      if not min then O.char o ' ';
      inline_record ~min o f
  | Args (t, { items; _ }) ->
      O.text o t;
      O.char o '(';
      list items;
      O.char o ')'

and inline_record ~min o f =
  match f.fields with
  | [] -> O.text o "{}"
  | fields ->
      O.text o (if min then "{" else "{ ");
      List.iteri
        (fun i (fd, _) ->
          if i > 0 then O.text o (if min then "," else ", ");
          O.key o fd.key;
          O.text o (if min then ":" else ": ");
          inline ~min o fd.value)
        fields;
      O.text o (if min then "}" else " }")

(* ── pretty ── *)

let has_comment = List.exists (function Comment _ -> true | _ -> false)

(* The comments of an entry's gap that stay on its line, and the rest. *)
let split_trailing g =
  let rec go acc = function
    | Comma :: rest -> go acc rest
    | Comment c :: rest -> if String.contains c '\n' then (List.rev (c :: acc), rest) else go (c :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  go [] g

(* Comments on their own lines, each with whether a blank line comes before
   it in the source, and whether one comes after the last of them. *)
let leading tr =
  let rec go acc blank run = function
    | [] -> (List.rev acc, blank)
    | Nl :: rest ->
        let run = run + 1 in
        go acc (blank || run >= 2) run rest
    | Comma :: rest -> go acc blank 0 rest
    | Comment c :: rest -> go ((c, blank) :: acc) false 0 rest
  in
  go [] false 0 tr

exception Too_wide

(* A positional payload or scalar array written inline, when it can be:
   nothing in it spans lines or holds a comment, and it fits in [budget]
   characters. Writing stops as soon as it can't fit (a text of more than
   4 × budget bytes is wider than budget), so each node costs O(budget)
   whatever it holds, and the pretty layout stays linear in the value
   (spec §7.1, "Work"). *)
let inline_fits budget n =
  let b = Buffer.create 64 in
  let cap = if budget > max_int / 8 then max_int else (4 * budget) + 4 in
  (* the characters of the bytes counted so far *)
  let width = ref 0 and counted = ref 0 in
  let check () =
    for i = !counted to Buffer.length b - 1 do
      if Char.code (Buffer.nth b i) land 0xC0 <> 0x80 then incr width
    done;
    counted := Buffer.length b;
    if !width > budget then raise_notrace Too_wide
  in
  let add s =
    if String.length s > cap then raise_notrace Too_wide;
    Buffer.add_string b s
  in
  let scalar (v : Value.t) spelling =
    match (v, spelling) with
    | String s, Source source ->
        if String.length source > cap || String.contains s '\n' then raise_notrace Too_wide;
        Escape.add_spelling b source 0 (String.length source)
    | String s, _ ->
        if String.length s > cap || String.contains s '\n' then raise_notrace Too_wide;
        Escape.add_string b s
    | _, Source source -> add source
    | Number n, _ -> add n
    | Bytes s, _ ->
        if String.length s > cap then raise_notrace Too_wide;
        Buffer.add_string b "x\"";
        Escape.add_hex b s 0 (String.length s);
        Buffer.add_char b '"'
    | (Array _ | Record _ | Variant _), _ -> ()
  in
  let rec go ~in_array n =
    (* said before [look] goes through the parts: this may be the attempt of
       each container around them *)
    (match n with
    | Args (_, { items = [ (Rec { fields = _ :: _; _ }, _) ]; _ })
    | Built (Record (_ :: _, _) | Variant (_, [ Record (_ :: _, _) ], _)) ->
        raise_notrace Too_wide
    | Built (Array (xs, _) | Variant (_, xs, _)) when List.compare_length_with xs budget > 0 -> raise_notrace Too_wide
    | _ -> ());
    (match look n with
    | Scalar (v, spelling) -> scalar v spelling
    | Arr { lead; items } ->
        if in_array || has_comment lead then raise_notrace Too_wide;
        Buffer.add_char b '[';
        list ~in_array:true items;
        Buffer.add_char b ']'
    | Rec f ->
        if in_array || f.fields <> [] || has_comment f.flead then raise_notrace Too_wide;
        add "{}"
    | Payload (t, f) ->
        if in_array || f.fields <> [] || has_comment f.flead then raise_notrace Too_wide;
        add t;
        add " {}"
    | Tag t -> add t
    | Args (t, { lead; items }) ->
        if has_comment lead then raise_notrace Too_wide;
        add t;
        Buffer.add_char b '(';
        list ~in_array items;
        Buffer.add_char b ')'
    | Built _ -> ());
    check ()
  and list ~in_array items =
    check ();
    List.iteri
      (fun i (x, g) ->
        if has_comment g then raise_notrace Too_wide;
        if i > 0 then Buffer.add_string b ", ";
        go ~in_array x)
      items
  in
  match go ~in_array:false n with
  | () -> Some (Buffer.contents b)
  | exception Too_wide -> None

type entry = { ekey : string option; moved : trivia list; node : node; gap : trivia list }

(* [broke]: a value was written over more than one line since it was reset. *)
type pretty = { options : options; o : O.t; mutable broke : bool }

let entries_of items = List.map (fun (x, g) -> { ekey = None; moved = []; node = x; gap = g }) items

(* [used]: the characters before the value on its line; [tail]: those after. *)
let rec render p ~ind ~used ~tail n =
  let inline_or_container a opener closer { lead; items } =
    let budget = p.options.width - used - tail in
    match if budget < 0 then None else inline_fits budget a with
    | Some text -> O.text p.o text
    | None ->
        O.text p.o opener;
        container p ~ind closer lead (entries_of items)
  in
  match look n with
  | Scalar (String s, _) when String.contains s '\n' ->
      p.broke <- true;
      O.block p.o (ind + p.options.indent) s
  | Scalar (v, spelling) -> scalar p.o v spelling
  | Tag t -> O.text p.o t
  | Arr { lead; items = [] } when not (has_comment lead) -> O.text p.o "[]"
  | Arr items as a -> inline_or_container a "[" "]" items
  | Args (t, items) as a -> inline_or_container a (t ^ "(") ")" items
  | Rec f -> record p ~ind f
  | Payload (t, f) ->
      O.text p.o t;
      O.char p.o ' ';
      record p ~ind f
  | Built _ -> ()

and record p ~ind f =
  O.char p.o '{';
  if f.fields = [] && not (has_comment f.flead) then O.char p.o '}'
  else
    container p ~ind "}" f.flead
      (List.map
         (fun (fd, g) -> { ekey = Some fd.key; moved = fd.before_colon @ fd.after_colon; node = fd.value; gap = g })
         f.fields)

(* A container after its opening bracket, an entry on each line. *)
and container p ~ind closer lead entries =
  p.broke <- true;
  O.char p.o '\n';
  body p ~ind:(ind + p.options.indent) ~top:false lead entries;
  O.spaces p.o ind;
  O.text p.o closer

(* The lines of a container's entries (or a file's items), each ending in a
   line break. *)
and body p ~ind ~top lead entries =
  let o = p.o in
  let first = ref true in
  let line ?(blank = false) () =
    if blank && not !first then O.char o '\n';
    first := false
  in
  let comment ?blank c =
    line ?blank ();
    O.spaces o ind;
    O.text o c;
    O.char o '\n'
  in
  let n = List.length entries in
  let comma = (not top) || n > 1 || p.options.stream in
  let force = ref false in
  let pre = ref lead in
  List.iteri
    (fun i e ->
      let comments, entry_blank = leading !pre in
      let forced () = let f = !force in force := false; f in
      List.iter (fun (c, bl) -> let f = forced () in comment ~blank:(bl || f) c) comments;
      let moved = List.filter_map (function Comment c -> Some c | _ -> None) e.moved in
      if moved <> [] then begin
        let key_blank =
          let rec go run = function
            | Nl :: rest -> run + 1 >= 2 || go (run + 1) rest
            | Comma :: rest -> go 0 rest
            | _ -> false
          in
          go 0 e.moved
        in
        let f = forced () in
        let bl = entry_blank || key_blank || f in
        List.iteri (fun j c -> comment ~blank:(j = 0 && bl) c) moved;
        line ()
      end
      else begin
        let f = forced () in
        line ~blank:(entry_blank || f) ()
      end;
      O.spaces o ind;
      let used =
        match e.ekey with
        | Some k ->
            O.key o k;
            O.text o ": ";
            ind + Escape.key_length k + 2
        | None -> ind
      in
      if top then p.broke <- false;
      render p ~ind ~used ~tail:(if comma then 1 else 0) e.node;
      if comma then if top then O.comma o else O.char o ',';
      let trail, rest = split_trailing e.gap in
      List.iter (fun c -> O.char o ' '; O.text o c) trail;
      O.char o '\n';
      if top && p.broke && i < n - 1 then force := true;
      pre := rest)
    entries;
  (* comments at the end *)
  let comments, _ = leading !pre in
  List.iter (fun (c, bl) -> comment ~blank:bl c) comments

(* ── files and values ── *)

(* [limited]: whether the text limit applies; [size]: about what is written. *)
let output ?sink ?size ~limited ~items (limits : Limits.t) =
  O.make ?limit:(if limited then Some limits.max_text_length else None) ~items ?size sink

let file ?sink ?size ~limited ?(limits = Limits.default) ?(options = default_options) style (doc : items) =
  let o = output ?sink ?size ~limited ~items:options.stream limits in
  (match style with
  | Pretty -> body { options; o; broke = false } ~ind:0 ~top:true doc.lead (entries_of doc.items)
  | Compact | Minimised ->
      let commas = List.compare_length_with doc.items 1 > 0 || options.stream in
      List.iter
        (fun (x, _) ->
          inline ~min:(style = Minimised) o x;
          if commas then O.comma o;
          O.char o '\n')
        doc.items);
  O.finish o

let format_items ?limits ?options style doc = file ~limited:true ?limits ?options style doc

let document ?(limits = Limits.default) ?(options = default_options) style text =
  if options.stream then Stream.check_text limits text else Parser.check_text limits text;
  Parser.document ~limits ~keep:(style = Pretty) ~checked:true text

let format ?limits ?options style text = format_items ?limits ?options style (document ?limits ?options style text)

let format_to sink ?limits ?options style text =
  ignore (file ~sink ~limited:true ?limits ?options style (document ?limits ?options style text))

let value ?sink ?(limits = Limits.default) ?(options = default_options) style v =
  let o = output ?sink ~size:(Value.length v) ~limited:(style = Pretty) ~items:false limits in
  (match style with
  | Pretty -> render { options; o; broke = false } ~ind:0 ~used:0 ~tail:0 (Built v)
  | Compact | Minimised -> inline ~min:(style = Minimised) o (Built v));
  O.finish o

let write ?limits ?options style v = value ?limits ?options style v
let write_to sink ?limits ?options style v = ignore (value ~sink ?limits ?options style v)

let values ?sink ?limits ?options style vs =
  let size = List.fold_left (fun sum v -> sum + Value.length v + 2) 0 vs in
  file ?sink ~size ~limited:(style = Pretty) ?limits ?options style { lead = []; items = List.map (fun v -> (Built v, [])) vs }

let write_all ?limits ?options style vs = values ?limits ?options style vs
let write_all_to sink ?limits ?options style vs = ignore (values ~sink ?limits ?options style vs)
