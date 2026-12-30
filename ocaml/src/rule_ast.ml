(* The syntax tree of the rule language (rules.md §3): rules on types, and
   the character sets, named patterns and functions of a schema file. Every
   part keeps its place, a line and a column. Parentheses are kept, as they
   count for nesting (§7.6), literals (§6.2) and the `len` bound (§9.2);
   operator chains are lists, so that nothing recurses per operator. *)

type pos = int * int

(* A number literal, without a sign: the digits of its whole part and of its
   fraction, if it has one, without `_`. *)
type lit = { digits : string; fraction : string option }

let count_cap = 1 lsl 40

type pat = { p : pnode; ppos : pos }

and pnode =
  | PStr of string  (** a literal: its code points after escapes *)
  | PRange of string * string  (** "a".."f": its two strings, checked at load (§5.1) *)
  | PRef of string  (** a character set or a named pattern, built-in sets included *)
  | PSeq of pat list  (** two or more *)
  | PAlt of pat list  (** two or more *)
  | POpt of pat
  | PStar of pat
  | PCount of pat * int * int option
      (** p*n..m, p*n (m = n) and p*n.. (no m); a count's value saturates
          at [count_cap] *)
  | PParen of pat
  | PCap of string * pat * (expr * expr) option  (** {name: p} and {name: p in a..b} *)

and expr = { e : enode; epos : pos }

and enode =
  | ENum of lit
  | EStr of string
  | EName of string
  | EParen of expr
  | ENeg of expr  (** a unary minus; a negative literal is [ENeg] of [ENum] *)
  | ENot of expr
  | EIf of expr * expr * expr
  | EOr of expr list  (** two or more *)
  | EAnd of expr list
  | ECmp of cmp * expr * expr
  | ERange of expr * expr * expr  (** a in x..y *)
  | ESet of expr * setlit list  (** a in { l, … } *)
  | EChain of expr * (aop * expr) list
      (** a sum (with + and -) or a term (with *, div and mod), grouped to the left *)
  | ELen of expr list  (** its arguments, as written: one is checked at load *)
  | EHas of expr list
  | ECall of string * expr list
  | EDefault of string * setlit  (** x ?? d *)

and cmp = Eq | Ne | Le | Ge | Lt | Gt
and aop = Add | Sub | Mul | Div | Mod

(* A literal of a set or after `??`: a number (true when negated) or a string. *)
and setlit = LNum of bool * lit | LStr of string

type cond = { c : cnode; otherwise : string option; cpos : pos }
and cnode = CIs of string * pat | CExpr of expr

type binder = { btag : string; bpos : pos; subs : sub list option (** [None]: no parentheses *) }
and sub = SSkip of pos | SName of string * pos | SBind of binder

type clause =
  | Case of binder * cond list * pos
  | Tag of pat * string option * pos  (** where tag is p [otherwise "m"] *)

type example = { ok : bool; value : Value.t; xpos : pos }
type rule = { by : string; bypos : pos; clauses : clause list; examples : example list }

type fndef = { fname : string; fpos : pos; params : (string * pos) list; body : expr }
type patdef = { pname : string; pdpos : pos; pbody : pat; conds : cond list }

type citem = { ci : citem_node; cipos : pos }
and citem_node = CChar of string | CRange of string * string | CName of string

type charsdef = { cname : string; cdpos : pos; items : citem list }

(* The definitions of the rule language, beside the types of a schema file;
   [seq] is the definition's place among all the file's definitions. *)
type top =
  | Fn of fndef * int
  | Pattern of patdef * int
  | Chars of charsdef * int

(* ── texts (§4.1) ── *)

(* A text that tools show as it is, a `by`, an `otherwise` or the advice of a
   `@deprecated`: no control or bidirectional character, U+2028 or U+2029. *)
let plain_text s =
  let rec go i =
    i >= String.length s
    ||
    let c = Utf8.decode s i in
    (not (Utf8.is_control c || Utf8.is_bidi c || Utf8.is_separator c)) && go (i + Utf8.length_of_lead (Char.code s.[i]))
  in
  go 0

(* Such a text says nothing: it is empty, or only spaces. *)
let blank_text s = String.for_all (( = ) ' ') s

let max_text = 512
let long_text s = String.length s > max_text && Utf8.length s > max_text

(* ── words and names (§3.1) ── *)

let words =
  [ "type"; "fn"; "pattern"; "chars"; "where"; "is"; "otherwise"; "in"; "by"; "ok"; "bad"; "tag"; "if"; "then"; "else";
    "and"; "or"; "not"; "div"; "mod"; "has"; "len" ]

let builtin_sets = [ "digit"; "upper"; "lower"; "alpha"; "alnum" ]
let is_word w = List.mem w words
let is_builtin_set w = List.mem w builtin_sets

(* A name of a character set, pattern, function, parameter, capture or
   binder argument. *)
let valid_name w = w <> "_" && w <> "import" && (not (is_word w)) && not (is_builtin_set w)

(* A name in a pattern: a character set or a named pattern, built-ins too. *)
let valid_pname w = w <> "_" && w <> "import" && not (is_word w)
