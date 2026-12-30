(* The parser of schema files (grammar.ebnf, "Schema files"; spec §14). It
   shares the data parser's whitespace, comments and quoted strings, with
   their error codes; anything else that breaks the grammar is
   `schema-syntax`. *)

open Schema_ast
module P = Parser
module Hashtbl = Ptbl

let max_type_depth = 128

let syntax st msg = P.fail st "schema-syntax" msg
let pos (st : P.st) = (st.line, st.col)
let fail_pos (l, c) code msg = Error.raise_at code l c msg
let is_upper c = c >= 'A' && c <= 'Z'
let is_lower c = c >= 'a' && c <= 'z'
let at st c = (not (P.eof st)) && P.peek st = c
let byte st k = P.byte_at st (st.P.pos + k)

(* Whether the text at the cursor is the keyword [w], not a longer word. *)
let at_word st w =
  let n = String.length w in
  st.P.pos + n <= st.P.stop
  && String.sub st.P.s st.P.pos n = w
  && (st.P.pos + n >= st.P.stop || not (P.is_ident_char st.P.s.[st.P.pos + n]))

let expect st c what =
  if at st c then P.adv1 st else syntax st (Printf.sprintf "expected %s, found %s" what (P.describe st))

let type_name st =
  if P.eof st || not (is_upper (P.peek st)) then syntax st ("expected a type name, found " ^ P.describe st);
  let p = pos st in
  (P.word st, p)

(* ── package names and versions (grammar `package_module`, spec §13.3) ── *)

let valid_segment s =
  String.length s > 0
  && (let c = s.[0] in is_lower c || (c >= '0' && c <= '9'))
  && s.[String.length s - 1] <> '.'
  && String.for_all (fun c -> is_lower c || (c >= '0' && c <= '9') || c = '.' || c = '_' || c = '-') s

let valid_package_name s =
  String.length s > 1
  && s.[0] = '@'
  &&
  match String.split_on_char '/' (String.sub s 1 (String.length s - 1)) with
  | [ a; b ] -> valid_segment a && valid_segment b
  | _ -> false

let valid_major s =
  s = "0" || (String.length s > 0 && s.[0] >= '1' && s.[0] <= '9' && String.for_all (fun c -> c >= '0' && c <= '9') s)

(* ── relative paths (grammar `path`) ── *)

let path_char c = P.is_ident_char c || c = '.' || c = '/' || c = '-'
let name_start c = P.is_ident_char c || c = '-'

let valid_path s =
  let parts = String.split_on_char '/' s in
  let rec ups = function "." :: rest -> names rest | ".." :: rest -> ups2 rest | _ -> false
  and ups2 = function ".." :: rest -> ups2 rest | rest -> names rest
  and names = function
    | [] -> false
    | l -> List.for_all (fun n -> String.length n > 0 && name_start n.[0] && n.[String.length n - 1] <> '.' && String.for_all path_char n) l
  in
  ups parts

(* ── attributes ── *)

let attribute st : attr =
  let ap = pos st in
  P.adv1 st;
  if P.eof st || not (is_lower (P.peek st) || P.peek st = '_') then syntax st ("expected an attribute's name, found " ^ P.describe st);
  let name = P.word st in
  let save_pos = st.pos and save_col = st.col in
  let space = pos st in
  while at st ' ' || at st '\t' do P.adv1 st done;
  if at st '(' && st.pos > save_pos then fail_pos space "attribute-space" "a space between an attribute's name and its '('";
  st.pos <- save_pos;
  st.col <- save_col;
  if at st '(' then begin
    let l = st.line and c = st.col in
    P.adv1 st;
    let _ = P.ws st in
    if at st ')' then fail_pos ap "attribute-arguments" "empty parentheses after an attribute";
    if P.eof st then Error.raise_at "unclosed-bracket" l c "a bracket that is never closed";
    let items = P.Values.entries st 0 ')' l c in
    { aname = name; apos = ap; args = Some items }
  end
  else { aname = name; apos = ap; args = None }

let attributes st =
  let rec go acc =
    if at st '@' then begin
      let a = attribute st in
      let _ = P.ws st in
      go (a :: acc)
    end
    else List.rev acc
  in
  go []

(* ── types ── *)

let open_level st depth =
  if depth + 1 > max_type_depth then
    P.fail st "type-too-deep" (Printf.sprintf "type expressions nest deeper than %d levels" max_type_depth)

(* `...Name`, at the dots: one token. *)
let spread st =
  P.adv1 st; P.adv1 st; P.adv1 st;
  if P.eof st then syntax st "expected a type name after '...'"
  else if is_lower (P.peek st) || P.peek st = '_' then begin
    let p = pos st in
    let w = P.word st in
    fail_pos p "row-parameter" ("a spread of the parameter " ^ w ^ ": row parameters are not part of the language")
  end
  else if not (is_upper (P.peek st)) then syntax st ("expected a type name right after '...', found " ^ P.describe st)
  else
    let n, p = type_name st in
    { sname = n; spos = p }

let at_spread st = at st '.' && byte st 1 = 46 && byte st 2 = 46

(* Does an atom start at the cursor? *)
let atom_starts st =
  (not (P.eof st))
  &&
  match P.peek st with
  | 'A' .. 'Z' | '(' | '{' | '<' -> true
  | 'a' .. 'z' | '_' ->
      let w = Rule_parser.peek_word st in
      not (w = "import" || w = "open" || Rule_ast.is_word w)
  | _ -> false

let rec type_ st depth : ty =
  if (not (P.eof st)) && is_upper (P.peek st) then begin
    let n, p = type_name st in
    Name (n, p, atoms st depth)
  end
  else atom st depth

(* The atoms that follow a type name or a tag: `Array Int`, `Cons a (List a)`. *)
and atoms st depth =
  let rec go acc =
    let _ = P.ws st in
    if atom_starts st then go (atom st depth :: acc) else List.rev acc
  in
  go []

and atom st depth : ty =
  if P.eof st then syntax st "expected a type, found the end of the input";
  match P.peek st with
  | 'A' .. 'Z' ->
      let n, p = type_name st in
      Name (n, p, [])
  | '(' ->
      open_level st depth;
      P.adv1 st;
      let _ = P.ws st in
      let t = type_ st (depth + 1) in
      let _ = P.ws st in
      expect st ')' "')'";
      t
  | '{' -> Record (record st depth false)
  | '<' -> Variant (variant st depth false)
  | 'a' .. 'z' | '_' ->
      let p = pos st in
      let w = P.word st in
      if w = "closed" then begin
        let _ = P.ws st in
        if at st '{' then Record (record st depth true)
        else if at st '<' then Variant (variant st depth true)
        else syntax st ("expected '{' or '<' after closed, found " ^ P.describe st)
      end
      else if w = "_" then fail_pos p "underscore-type" "'_' is no type: write < > for any tags, Any for any value, or use a parameter"
      else if w = "open" then fail_pos p "schema-syntax" "open is kept for later versions: it is no type parameter"
      else if Rule_ast.is_word w || Rule_ast.is_builtin_set w then
        fail_pos p "schema-syntax" (Error.quote w ^ " is a word of the rule language, no type parameter")
      else Param (w, p)
  | _ -> syntax st ("expected a type, found " ^ P.describe st)

and record st depth closed : record =
  let rp = pos st in
  open_level st depth;
  P.adv1 st;
  let _ = P.ws st in
  let rec go acc =
    if at st '}' then (P.adv1 st; List.rev acc)
    else begin
      let m = member st (depth + 1) in
      let _ = P.ws st in
      if at st ',' then begin
        P.adv1 st;
        let _ = P.ws st in
        go (m :: acc)
      end
      else if at st '}' then (P.adv1 st; List.rev (m :: acc))
      else syntax st ("expected ',' or '}' in a record type, found " ^ P.describe st)
    end
  in
  { rclosed = closed; members = go []; rpos = rp }

and member st depth : member =
  let attrs = attributes st in
  if at_spread st then begin
    (match attrs with a :: _ -> fail_pos a.apos "attribute-on-spread" "an attribute on a spread" | [] -> ());
    FSpread (spread st)
  end
  else begin
    let kp = pos st in
    let key =
      if P.eof st then syntax st "expected a field, found the end of the input"
      else
        match P.peek st with
        | '"' ->
            if P.is_triple st then syntax st "a block string can't be a field's key";
            P.basic_string st
        | 'a' .. 'z' | '_' -> P.word st
        | _ -> syntax st ("expected a field, found " ^ P.describe st)
    in
    let _ = P.ws st in
    let optional = if at st '?' then (P.adv1 st; let _ = P.ws st in true) else false in
    expect st ':' "':' after a field's key";
    let _ = P.ws st in
    let t = type_ st depth in
    Field { key; kpos = kp; optional; fattrs = attrs; fty = t }
  end

and variant st depth closed : variant =
  let vp = pos st in
  open_level st depth;
  P.adv1 st;
  let _ = P.ws st in
  let bar = at st '|' in
  if bar then (P.adv1 st; let _ = P.ws st in ());
  let alts =
    (* `< | >` is an error: a tag or a spread follows a bar *)
    if (not bar) && at st '>' then (P.adv1 st; [])
    else
      let rec go acc =
        let a = alt st (depth + 1) in
        let _ = P.ws st in
        if at st '|' then begin
          P.adv1 st;
          let _ = P.ws st in
          go (a :: acc)
        end
        else if at st '>' then (P.adv1 st; List.rev (a :: acc))
        else syntax st ("expected '|' or '>' in a variant type, found " ^ P.describe st)
      in
      go []
  in
  { vclosed = closed; alts; vpos = vp }

and alt st depth : alt =
  let attrs = attributes st in
  if at_spread st then begin
    (match attrs with a :: _ -> fail_pos a.apos "attribute-on-spread" "an attribute on a spread" | [] -> ());
    VSpread (spread st)
  end
  else begin
    if P.eof st || not (is_upper (P.peek st)) then syntax st ("expected a tag, found " ^ P.describe st);
    let tp = pos st in
    let tag = P.word st in
    Case { tag; tpos = tp; cattrs = attrs; args = atoms st depth }
  end

(* ── imports ── *)

let module_end st = P.eof st || (match P.peek st with ' ' | '\t' | '\n' | '\r' | '(' -> true | _ -> false)

let module_ref st ipos : module_ref =
  let take_token () =
    let p = st.P.pos in
    while not (module_end st) do P.adv st done;
    String.sub st.s p (st.pos - p)
  in
  if P.eof st then syntax st "expected a module, found the end of the input"
  else if at_word st "std" && byte st 3 = 47 then begin
    P.adv1 st; P.adv1 st; P.adv1 st; P.adv1 st;
    if P.eof st || not (is_lower (P.peek st) || P.peek st = '_') then syntax st ("expected a module's name after std/, found " ^ P.describe st);
    Std (P.word st)
  end
  else
    match P.peek st with
    | '@' ->
        let tok = take_token () in
        let name, version =
          match String.index_from_opt tok 1 '@' with
          | Some i -> (String.sub tok 0 i, Some (String.sub tok (i + 1) (String.length tok - i - 1)))
          | None -> (tok, None)
        in
        if not (valid_package_name name) then
          fail_pos ipos "unknown-module" ("no such module: " ^ Error.quote tok ^ " is no package name (@org/name, in lowercase)");
        (match version with
        | Some v when not (valid_major v) ->
            fail_pos ipos "import-version" ("an import names a major version only (@1), not " ^ Error.quote ("@" ^ v))
        | _ -> ());
        Package (name, version)
    | '.' ->
        let dots = byte st 1 = 47 || (byte st 1 = 46 && byte st 2 = 47) in
        if dots then begin
          let p = st.pos in
          while (not (P.eof st)) && path_char (P.peek st) do P.adv1 st done;
          let path = String.sub st.s p (st.pos - p) in
          if not (valid_path path) then syntax st ("not a relative import's path: " ^ Error.quote path);
          Path path
        end
        else begin
          let tok = take_token () in
          if tok = "." then syntax st "'.' alone is no module";
          fail_pos ipos "unknown-module" ("no such module: " ^ Error.quote tok)
        end
    | _ -> syntax st ("expected a module (std/time, @org/name, ./file), found " ^ P.describe st)

let import st : import =
  let ip = pos st in
  for _ = 1 to 6 do P.adv1 st done;
  let _ = P.ws st in
  let m = module_ref st ip in
  let _ = P.ws st in
  expect st '(' "'(' and the names imported";
  let _ = P.ws st in
  if at st ')' then fail_pos (pos st) "unknown-import" "an import that names no type";
  let rec go acc =
    let n = type_name st in
    let _ = P.ws st in
    if at st ',' then begin
      P.adv1 st;
      let _ = P.ws st in
      if at st ')' then (P.adv1 st; List.rev (n :: acc)) else go (n :: acc)
    end
    else if at st ')' then (P.adv1 st; List.rev (n :: acc))
    else syntax st ("expected ',' or ')' in an import, found " ^ P.describe st)
  in
  { ipos = ip; module_ = m; names = go [] }

(* ── definitions ── *)

let typedef st seq : def =
  let attrs = attributes st in
  if not (at_word st "type") then syntax st ("expected 'type', found " ^ P.describe st);
  let tp = pos st in
  for _ = 1 to 4 do P.adv1 st done;
  let _ = P.ws st in
  let name, np = type_name st in
  let rec params acc =
    let _ = P.ws st in
    if (not (P.eof st)) && (is_lower (P.peek st) || P.peek st = '_')
       && not (at_word st "type" || at_word st "import" || at_word st "closed" || at_word st "open")
    then begin
      let p = pos st in
      let w = P.word st in
      if Rule_ast.is_word w || Rule_ast.is_builtin_set w then
        fail_pos p "schema-syntax" (Error.quote w ^ " is a word of the rule language, no type parameter");
      params ((w, p) :: acc)
    end
    else List.rev acc
  in
  let ps = params [] in
  expect st '=' "'='";
  let _ = P.ws st in
  let paren = at st '(' in
  let body = type_ st 0 in
  let save = (st.P.pos, st.line, st.col) in
  let _ = P.ws st in
  let rule =
    if at_word st "by" then Some (Rule_parser.rule st)
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      None
    end
  in
  { name; npos = np; typos = tp; params = ps; body; dattrs = attrs; paren; rule; seq }

(* Names of the rule language that clash (rules.md §3.1): a capture,
   parameter or binder named like a character set, pattern or function of
   the file, also one defined after it: `schema-syntax`, checked once the
   whole file is read. The first in source order. *)
let check_names (defs : def list) (tops : Rule_ast.top list) =
  let open Rule_ast in
  let defined = Hashtbl.create 16 in
  List.iter
    (function
      | Fn (f, _) -> Hashtbl.replace defined f.fname ()
      | Pattern (p, _) -> Hashtbl.replace defined p.pname ()
      | Chars (c, _) -> Hashtbl.replace defined c.cname ())
    tops;
  if Hashtbl.length defined > 0 then begin
    let check (n, (l, c)) =
      if Hashtbl.mem defined n then
        Error.raise_at "schema-syntax" l c (Error.quote n ^ " is the name of a character set, pattern or function of this file")
    in
    let rec pat (x : pat) =
      match x.p with
      | PStr _ | PRange _ | PRef _ -> ()
      | PSeq l | PAlt l -> List.iter pat l
      | POpt y | PStar y | PCount (y, _, _) | PParen y -> pat y
      | PCap (n, y, _) -> check (n, x.ppos); pat y
    in
    let cond (c : cond) = match c.c with CIs (_, p) -> pat p | CExpr _ -> () in
    let rec binder b =
      List.iter (function SSkip _ -> () | SName (n, q) -> check (n, q) | SBind b -> binder b) (Option.value b.subs ~default:[])
    in
    let items =
      List.map (fun (d : def) -> (d.seq, `Type d)) defs
      @ List.map (function (Fn (_, i) | Pattern (_, i) | Chars (_, i)) as t -> (i, `Top t)) tops
      |> List.sort (fun (a, _) (b, _) -> compare a b)
    in
    List.iter
      (function
        | _, `Type (d : def) -> (
            match d.rule with
            | None -> ()
            | Some r ->
                List.iter
                  (function Case (b, cs, _) -> binder b; List.iter cond cs | Tag (p, _, _) -> pat p)
                  r.clauses)
        | _, `Top (Fn (f, _)) -> List.iter check f.params
        | _, `Top (Pattern (p, _)) -> pat p.pbody; List.iter cond p.conds
        | _, `Top (Chars _) -> ())
      items
  end

(* The bytes of the largest schema text, given in code or in a file (§13.3). *)
let max_text = 1024 * 1024

let check_size text =
  if String.length text > max_text then
    raise
      (Error.Haus_error
         { code = "file-too-large"; message = Printf.sprintf "the schema has %d bytes, more than 1 MiB" (String.length text); place = Error.Nowhere })

let parse (text : string) : file =
  check_size text;
  P.check_utf8 text;
  let st = P.make Limits.default text in
  P.start st;
  let _ = P.ws st in
  let rec go imports defs tops seq =
    if P.eof st then begin
      let defs = List.rev defs and tops = List.rev tops in
      check_names defs tops;
      { imports = List.rev imports; defs; tops; bytes = String.length text }
    end
    else if at_word st "import" then begin
      if seq > 0 then syntax st "the imports come first: move this one before the definitions of the file";
      let i = import st in
      let _ = P.ws st in
      go (i :: imports) defs tops seq
    end
    else if at st '@' || at_word st "type" then begin
      let d = typedef st seq in
      let _ = P.ws st in
      go imports (d :: defs) tops (seq + 1)
    end
    else
      let top =
        if at_word st "fn" then Some (Rule_ast.Fn (Rule_parser.fndef st, seq))
        else if at_word st "pattern" then Some (Rule_ast.Pattern (Rule_parser.patdef st, seq))
        else if at_word st "chars" then Some (Rule_ast.Chars (Rule_parser.charsdef st, seq))
        else None
      in
      match top with
      | Some t ->
          let _ = P.ws st in
          go imports defs (t :: tops) (seq + 1)
      | None -> syntax st ("expected 'import', 'type', 'fn', 'pattern' or 'chars', found " ^ P.describe st)
  in
  go [] [] [] 0
