(* The parser of the rule language (rules.md §3, grammar.ebnf): a type's
   rule, and the `fn`, `pattern` and `chars` definitions of a schema file. It
   reads with the data parser's blanks and quoted strings, so comments and
   strings have their codes (core §14); anything else that breaks the grammar
   is `schema-syntax`.

   Nesting recurses once per level as written, and stops with
   `rule-too-large` past [max_depth] levels (§7.6); operator chains, sequences
   and alternatives are read in loops. *)

open Rule_ast
module P = Parser

let max_depth = 128

let syntax st msg = P.fail st "schema-syntax" msg
let pos (st : P.st) = (st.line, st.col)
let at st c = (not (P.eof st)) && P.peek st = c
let byte st k = P.byte_at st (st.P.pos + k)
let is_upper c = c >= 'A' && c <= 'Z'
let is_lower c = (c >= 'a' && c <= 'z') || c = '_'
let is_digit c = c >= '0' && c <= '9'

(* Whether the text at the cursor is the word [w], not a longer word. *)
let at_word st w =
  let n = String.length w in
  st.P.pos + n <= st.P.stop
  && String.sub st.P.s st.P.pos n = w
  && (st.P.pos + n >= st.P.stop || not (P.is_ident_char st.P.s.[st.P.pos + n]))

let at_any_word st ws = List.exists (at_word st) ws

(* The identifier at the cursor, without reading it. *)
let peek_word st =
  let i = ref st.P.pos in
  while !i < st.P.stop && P.is_ident_char st.P.s.[!i] do incr i done;
  String.sub st.P.s st.P.pos (!i - st.P.pos)

let ws st = ignore (P.ws st)

let expect st c what =
  if at st c then P.adv1 st else syntax st (Printf.sprintf "expected %s, found %s" what (P.describe st))

let expect_word st w =
  if at_word st w then String.iter (fun _ -> P.adv1 st) w
  else syntax st (Printf.sprintf "expected '%s', found %s" w (P.describe st))

let deeper st depth =
  if depth + 1 > max_depth then
    P.fail st "rule-too-large" (Printf.sprintf "nested deeper than %d levels" max_depth);
  depth + 1

(* A name (§3.1): not `_`, a word, `import` or a built-in character set. *)
let name st =
  if P.eof st || not (is_lower (P.peek st)) then syntax st ("expected a name, found " ^ P.describe st);
  let p = pos st in
  let w = P.word st in
  if not (valid_name w) then Error.raise_at "schema-syntax" (fst p) (snd p) (Error.quote w ^ " is no name: it is a word or a built-in character set");
  (w, p)

(* A basic string at its quote: its code points (never a block string, §3.2). *)
let str st =
  if not (at st '"') then syntax st ("expected a string, found " ^ P.describe st);
  P.basic_string st

(* A number (§3.2): 0, or 1-9 and digits with single `_` between digits, and
   for a literal ([fraction]) optionally `.` and more digits; not directly followed
   by a letter, a digit, `_` or a `.` that doesn't start `..`. *)
let nat ?(fraction = false) st : lit =
  if P.eof st || not (is_digit (P.peek st)) then syntax st ("expected a number, found " ^ P.describe st);
  let l0 = st.P.line and c0 = st.P.col and p0 = st.P.pos in
  let digit k = let c = byte st k in c >= 48 && c <= 57 in
  let digits () =
    let b = Buffer.create 8 in
    let rec go () =
      if at st '_' && digit 1 then P.adv1 st;
      if digit 0 then (Buffer.add_char b (P.peek st); P.adv1 st; go ())
    in
    go ();
    Buffer.contents b
  in
  let whole = if P.peek st = '0' then (P.adv1 st; "0") else digits () in
  let part = if fraction && at st '.' && digit 1 then (P.adv1 st; Some (digits ())) else None in
  (* at most 1000 characters, its `_` counted, as a core number literal (§3.2) *)
  if st.P.pos - p0 > 1000 then Error.raise_at "number-too-long" l0 c0 "a number longer than 1000 characters";
  if (not (P.eof st)) && (P.is_ident_char (P.peek st) || (P.peek st = '.' && byte st 1 <> 46)) then
    syntax st ("a number can't be directly followed by " ^ P.describe st);
  { digits = whole; fraction = part }

let number st = nat ~fraction:true st
let count_of (l : lit) = if String.length l.digits > 12 then count_cap else int_of_string l.digits

(* ── expressions (§3.3) ── *)

(* A literal of a set or after `??`: "-"? nat | basic_string, no blank after the minus. *)
let literal st =
  if at st '"' then LStr (str st)
  else if at st '-' then (P.adv1 st; LNum (true, number st))
  else LNum (false, number st)

let rec expr st depth : expr =
  let p = pos st in
  if at_word st "if" then begin
    let depth = deeper st depth in
    expect_word st "if";
    ws st;
    let c = expr st depth in
    ws st;
    expect_word st "then";
    ws st;
    let a = expr st depth in
    ws st;
    expect_word st "else";
    ws st;
    let b = expr st depth in
    { e = EIf (c, a, b); epos = p }
  end
  else disj st depth

(* A chain of [item]s joined by the word [w]: a loop, not a recursion. *)
and joined st depth w item mk =
  let p = pos st in
  let first = item st depth in
  let rec go acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at_word st w then begin
      expect_word st w;
      ws st;
      go (item st depth :: acc)
    end
    else begin
      let a, l, c = save in
      st.pos <- a; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  match go [ first ] with [ x ] -> x | xs -> { e = mk xs; epos = p }

and disj st depth = joined st depth "or" conj (fun xs -> EOr xs)
and conj st depth = joined st depth "and" neg (fun xs -> EAnd xs)

and neg st depth =
  if at_word st "not" then begin
    let p = pos st in
    let depth = deeper st depth in
    expect_word st "not";
    ws st;
    { e = ENot (neg st depth); epos = p }
  end
  else cmp st depth

and cmp st depth =
  let p = pos st in
  let a = sum st depth in
  let save = (st.P.pos, st.line, st.col) in
  let restore () = let x, l, c = save in st.pos <- x; st.line <- l; st.col <- c in
  ws st;
  let op2 s = byte st 0 = Char.code s.[0] && byte st 1 = Char.code s.[1] in
  let binop op n =
    for _ = 1 to n do P.adv1 st done;
    ws st;
    { e = ECmp (op, a, sum st depth); epos = p }
  in
  if op2 "==" then binop Eq 2
  else if op2 "!=" then binop Ne 2
  else if op2 "<=" then binop Le 2
  else if op2 ">=" then binop Ge 2
  else if at st '<' then binop Lt 1
  else if at st '>' then binop Gt 1
  else if at_word st "in" then begin
    expect_word st "in";
    ws st;
    if at st '{' then begin
      P.adv1 st;
      ws st;
      let rec items acc =
        let l = literal st in
        ws st;
        if at st ',' then (P.adv1 st; ws st; items (l :: acc))
        else (expect st '}' "',' or '}' in a set"; List.rev (l :: acc))
      in
      { e = ESet (a, items []); epos = p }
    end
    else begin
      let lo = sum st depth in
      ws st;
      if not (at st '.' && byte st 1 = 46) then syntax st ("expected '..', found " ^ P.describe st);
      P.adv1 st; P.adv1 st;
      ws st;
      let hi = sum st depth in
      { e = ERange (a, lo, hi); epos = p }
    end
  end
  else (restore (); a)

(* A left-grouped chain of operands and operators, read in a loop. *)
and chain st depth operand op_at =
  let p = pos st in
  let first = operand st depth in
  let rec go acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    match op_at st with
    | Some (op, n) ->
        for _ = 1 to n do P.adv1 st done;
        ws st;
        go ((op, operand st depth) :: acc)
    | None ->
        let x, l, c = save in
        st.pos <- x; st.line <- l; st.col <- c;
        List.rev acc
  in
  match go [] with [] -> first | ops -> { e = EChain (first, ops); epos = p }

and sum st depth =
  chain st depth term (fun st -> if at st '+' then Some (Add, 1) else if at st '-' then Some (Sub, 1) else None)

and term st depth =
  chain st depth unary (fun st ->
      if at st '*' then Some (Mul, 1)
      else if at_word st "div" then Some (Div, 3)
      else if at_word st "mod" then Some (Mod, 3)
      else None)

and args st depth =
  expect st '(' "'('";
  ws st;
  if at st ')' then (P.adv1 st; [])
  else
    let rec go acc =
      let a = expr st depth in
      ws st;
      if at st ',' then (P.adv1 st; ws st; go (a :: acc))
      else (expect st ')' "',' or ')'"; List.rev (a :: acc))
    in
    go []

and unary st depth : expr =
  let p = pos st in
  if P.eof st then syntax st "expected an expression, found the end of the input";
  match P.peek st with
  | '-' ->
      P.adv1 st;
      ws st;
      if (not (P.eof st)) && is_digit (P.peek st) then
        (* a negative literal: no level (§7.6) *)
        { e = ENeg { e = ENum (number st); epos = p }; epos = p }
      else
        let depth = deeper st depth in
        { e = ENeg (unary st depth); epos = p }
  | '0' .. '9' -> { e = ENum (number st); epos = p }
  | '"' -> { e = EStr (str st); epos = p }
  | '(' ->
      let depth = deeper st depth in
      P.adv1 st;
      ws st;
      let x = expr st depth in
      ws st;
      expect st ')' "')'";
      { e = EParen x; epos = p }
  | c when is_lower c -> (
      let w = peek_word st in
      if w = "len" || w = "has" then begin
        expect_word st w;
        ws st;
        if not (at st '(') then syntax st (w ^ " stands only as a call: " ^ w ^ "(…)");
        let depth = deeper st depth in
        let xs = args st depth in
        { e = (if w = "len" then ELen xs else EHas xs); epos = p }
      end
      else
        let n, _ = name st in
        let save = (st.P.pos, st.line, st.col) in
        ws st;
        if at st '(' then begin
          let depth = deeper st depth in
          { e = ECall (n, args st depth); epos = p }
        end
        else if at st '?' && byte st 1 = 63 then begin
          P.adv1 st; P.adv1 st;
          ws st;
          { e = EDefault (n, literal st); epos = p }
        end
        else begin
          let x, l, c = save in
          st.pos <- x; st.line <- l; st.col <- c;
          { e = EName n; epos = p }
        end)
  | _ -> syntax st ("expected an expression, found " ^ P.describe st)

(* ── patterns (§3.3, §5) ── *)

(* Can the text at the cursor start a part of a pattern? *)
let part_starts st =
  (not (P.eof st))
  &&
  match P.peek st with
  | '"' | '(' | '{' -> true
  | c when is_lower c -> valid_pname (peek_word st)
  | _ -> false

let rec pattern st depth : pat =
  let p = pos st in
  let first = pseq st depth in
  let rec go acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at st '|' then (P.adv1 st; ws st; go (pseq st depth :: acc))
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  match go [ first ] with [ x ] -> x | xs -> { p = PAlt xs; ppos = p }

and pseq st depth =
  let p = pos st in
  let first = prep st depth in
  let rec go acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if part_starts st then begin
      let end_of_last, _, _ = save in
      if st.pos = end_of_last then syntax st "a blank stands between two parts of a pattern";
      go (prep st depth :: acc)
    end
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  match go [ first ] with [ x ] -> x | xs -> { p = PSeq xs; ppos = p }

and prep st depth =
  let p = pos st in
  let x = pprim st depth in
  if at st '?' then (P.adv1 st; { p = POpt x; ppos = p })
  else if at st '*' then begin
    P.adv1 st;
    if (not (P.eof st)) && is_digit (P.peek st) then begin
      let nl = nat st in
      let n = count_of nl in
      if at st '.' && byte st 1 = 46 then begin
        P.adv1 st; P.adv1 st;
        if (not (P.eof st)) && is_digit (P.peek st) then
          let ml = nat st in
          let m = count_of ml in
          (* two counts past the cap keep their order, for a reversed count (§5.1) *)
          let n, m =
            if n < count_cap || m < count_cap then (n, m)
            else
              let c = compare (String.length ml.digits, ml.digits) (String.length nl.digits, nl.digits) in
              (count_cap + 1, count_cap + 1 + c)
          in
          { p = PCount (x, n, Some m); ppos = p }
        else { p = PCount (x, n, None); ppos = p }
      end
      else { p = PCount (x, n, Some n); ppos = p }
    end
    else { p = PStar x; ppos = p }
  end
  else x

and pprim st depth : pat =
  let p = pos st in
  if P.eof st then syntax st "expected a pattern, found the end of the input";
  match P.peek st with
  | '"' ->
      let a = str st in
      if at st '.' && byte st 1 = 46 then begin
        P.adv1 st; P.adv1 st;
        if not (at st '"') then syntax st ("expected a string right after '..', found " ^ P.describe st);
        { p = PRange (a, str st); ppos = p }
      end
      else { p = PStr a; ppos = p }
  | '(' ->
      let depth = deeper st depth in
      P.adv1 st;
      ws st;
      let x = pattern st depth in
      ws st;
      expect st ')' "')'";
      { p = PParen x; ppos = p }
  | '{' ->
      let depth = deeper st depth in
      P.adv1 st;
      ws st;
      let n, _ = name st in
      ws st;
      expect st ':' "':' after a capture's name";
      ws st;
      let x = pattern st depth in
      ws st;
      let range =
        if at_word st "in" then begin
          expect_word st "in";
          ws st;
          let lo = sum st depth in
          ws st;
          if not (at st '.' && byte st 1 = 46) then syntax st ("expected '..', found " ^ P.describe st);
          P.adv1 st; P.adv1 st;
          ws st;
          let hi = sum st depth in
          ws st;
          Some (lo, hi)
        end
        else None
      in
      expect st '}' "'}'";
      { p = PCap (n, x, range); ppos = p }
  | c when is_lower c ->
      let w = peek_word st in
      if not (valid_pname w) then syntax st ("expected a pattern, found the word " ^ w);
      ignore (P.word st);
      { p = PRef w; ppos = p }
  | _ -> syntax st ("expected a pattern, found " ^ P.describe st)

(* ── conditions, clauses, rules (§3.3, §4) ── *)

let otherwise st =
  let save = (st.P.pos, st.line, st.col) in
  ws st;
  if at_word st "otherwise" then (expect_word st "otherwise"; ws st; Some (str st))
  else begin
    let x, l, c = save in
    st.pos <- x; st.line <- l; st.col <- c;
    None
  end

(* `name is pattern` when a name is followed by the word `is`, else an expression. *)
let cond st : cond =
  let p = pos st in
  let is_cond =
    (not (P.eof st))
    && is_lower (P.peek st)
    &&
    let save = (st.P.pos, st.line, st.col) in
    ignore (P.word st);
    ws st;
    let r = at_word st "is" in
    let x, l, c = save in
    st.pos <- x; st.line <- l; st.col <- c;
    r
  in
  let c =
    if is_cond then begin
      let n, _ = name st in
      ws st;
      expect_word st "is";
      ws st;
      CIs (n, pattern st 0)
    end
    else CExpr (expr st 0)
  in
  { c; otherwise = otherwise st; cpos = p }

(* Conditions after `:` or `where`, separated by commas, ending where [stop]
   follows a comma (or nothing follows one). *)
let conds st ~stop =
  let rec go acc =
    let c = cond st in
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at st ',' then begin
      P.adv1 st;
      ws st;
      if P.eof st || stop st then List.rev (c :: acc) else go (c :: acc)
    end
    else begin
      let x, l, c' = save in
      st.pos <- x; st.line <- l; st.col <- c';
      List.rev (c :: acc)
    end
  in
  go []

let tag st =
  if P.eof st || not (is_upper (P.peek st)) then syntax st ("expected a tag, found " ^ P.describe st);
  let p = pos st in
  (P.word st, p)

let rec binder st depth : binder =
  let t, p = tag st in
  let save = (st.P.pos, st.line, st.col) in
  ws st;
  if at st '(' then begin
    P.adv1 st;
    ws st;
    let rec go acc =
      let s =
        if at st '_' && not (P.is_ident_char (Char.chr (max 0 (byte st 1)))) then (let q = pos st in P.adv1 st; SSkip q)
        else if (not (P.eof st)) && is_upper (P.peek st) then SBind (binder st (deeper st depth))
        else let n, q = name st in SName (n, q)
      in
      ws st;
      if at st ',' then (P.adv1 st; ws st; go (s :: acc))
      else (expect st ')' "',' or ')' in a binder"; List.rev (s :: acc))
    in
    { btag = t; bpos = p; subs = Some (go []) }
  end
  else begin
    let x, l, c = save in
    st.pos <- x; st.line <- l; st.col <- c;
    { btag = t; bpos = p; subs = None }
  end

(* Codes an example keeps (§8.1): those of comments, blanks, strings and
   limits. *)
let kept_codes =
  [ "number-too-long"; "exponent-too-large"; "nesting-too-deep"; "unterminated-string"; "string-line-break"; "control-character"; "bidi-control"; "invalid-escape";
    "invalid-unicode-escape"; "unterminated-comment"; "stray-slash"; "lone-carriage-return";
    "unterminated-block-string"; "block-string-opening"; "block-string-closing"; "block-string-indent" ]

(* `ok A, B, …` or `bad A, B, …`: each value one example (§4.4), in order. *)
let examples_of st : example list =
  let ok = at_word st "ok" in
  expect_word st (if ok then "ok" else "bad");
  ws st;
  let rec values acc =
    let p = pos st in
    if P.eof st then syntax st "expected an example's value, found the end of the input";
    let v =
      try P.Values.value st 0
      with Error.Haus_error e when not (List.mem e.code kept_codes) ->
        raise (Error.Haus_error { e with code = "schema-syntax"; message = "an example that is no haus value: " ^ e.message })
    in
    let acc = { ok; value = v; xpos = p } :: acc in
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at st ',' then begin
      P.adv1 st;
      ws st;
      if P.eof st || at st ',' || at_word st "ok" || at_word st "bad" then
        syntax st "a comma after an example's last value";
      values acc
    end
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  values []

let clause_end st = at_any_word st [ "where"; "ok"; "bad" ]

let clause st : clause =
  let p = pos st in
  expect_word st "where";
  ws st;
  if at_word st "tag" then begin
    expect_word st "tag";
    ws st;
    expect_word st "is";
    ws st;
    let pt = pattern st 0 in
    Tag (pt, otherwise st, p)
  end
  else begin
    let b = binder st 0 in
    ws st;
    expect st ':' "':' after a binder";
    ws st;
    Case (b, conds st ~stop:clause_end, p)
  end

(* A rule, at `by`: by "…", clauses, then one or more examples (§3.3). *)
let rule st : rule =
  let bp = pos st in
  expect_word st "by";
  ws st;
  let by = str st in
  let rec clauses acc =
    ws st;
    if at_word st "where" then clauses (clause st :: acc) else List.rev acc
  in
  let cs = clauses [] in
  let rec examples acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at_word st "ok" || at_word st "bad" then examples (List.rev_append (examples_of st) acc)
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  ws st;
  if not (at_word st "ok" || at_word st "bad") then syntax st ("expected a clause or an example, found " ^ P.describe st);
  { by; bypos = bp; clauses = cs; examples = examples [] }

(* ── definitions ── *)

let def_end st = at_any_word st [ "type"; "fn"; "pattern"; "chars"; "import" ] || at st '@'

let fndef st : fndef =
  let p = pos st in
  expect_word st "fn";
  ws st;
  let n, _ = name st in
  ws st;
  expect st '(' "'(' after a function's name";
  ws st;
  let params =
    if at st ')' then (P.adv1 st; [])
    else
      let rec go acc =
        let x = name st in
        ws st;
        if at st ',' then (P.adv1 st; ws st; go (x :: acc))
        else (expect st ')' "',' or ')' in a function's parameters"; List.rev (x :: acc))
      in
      go []
  in
  ws st;
  expect st '=' "'='";
  ws st;
  { fname = n; fpos = p; params; body = expr st 0 }

let patdef st : patdef =
  let p = pos st in
  expect_word st "pattern";
  ws st;
  let n, _ = name st in
  ws st;
  expect st '=' "'='";
  ws st;
  let body = pattern st 0 in
  let save = (st.P.pos, st.line, st.col) in
  ws st;
  let cs =
    if at_word st "where" then (expect_word st "where"; ws st; conds st ~stop:def_end)
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      []
    end
  in
  { pname = n; pdpos = p; pbody = body; conds = cs }

let charsdef st : charsdef =
  let p = pos st in
  expect_word st "chars";
  ws st;
  let n, _ = name st in
  ws st;
  expect st '=' "'='";
  ws st;
  let item () =
    let q = pos st in
    if at st '"' then begin
      let a = str st in
      if at st '.' && byte st 1 = 46 then begin
        P.adv1 st; P.adv1 st;
        if not (at st '"') then syntax st ("expected a string right after '..', found " ^ P.describe st);
        { ci = CRange (a, str st); cipos = q }
      end
      else { ci = CChar a; cipos = q }
    end
    else if (not (P.eof st)) && is_lower (P.peek st) && valid_pname (peek_word st) then { ci = CName (P.word st); cipos = q }
    else syntax st ("expected a character, a range or a character set, found " ^ P.describe st)
  in
  let rec go acc =
    let save = (st.P.pos, st.line, st.col) in
    ws st;
    if at st '|' then (P.adv1 st; ws st; go (item () :: acc))
    else begin
      let x, l, c = save in
      st.pos <- x; st.line <- l; st.col <- c;
      List.rev acc
    end
  in
  let first = item () in
  { cname = n; cdpos = p; items = go [ first ] }
