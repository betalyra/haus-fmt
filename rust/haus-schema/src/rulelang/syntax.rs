//! The rule language's syntax (spec/rules.md §3): its trees, and the reader
//! the schema file's parser calls where a rule language part stands (a
//! `chars`, `fn` or `pattern` definition, or a type's rule after `by`).
//!
//! Patterns, expressions and binders are kept in arenas, each node after the
//! nodes inside it, so a node's subtree is the run of ids that ends at it:
//! every pass over a tree is a loop over that run, with no recursion, however
//! deep the text nests. The reader is an explicit stack machine for the same
//! reason (§7.7): it reads text nested up to [`MAX_TEXT_DEPTH`] levels, and
//! operator chains of any length, without recursing per level or per operator.

use crate::syntax::Fail;
use haus::ErrorCode as Code;
use haus::rules::CmpOp;

/// The deepest text the reader reads, as §7.5 counts levels before
/// inlining; deeper is `rule-too-large` (§7.7).
pub const MAX_TEXT_DEPTH: u32 = 2000;

/// The words of the rule language (§3.1).
pub const WORDS: [&str; 22] = [
    "type",
    "fn",
    "pattern",
    "chars",
    "where",
    "is",
    "otherwise",
    "in",
    "by",
    "ok",
    "bad",
    "tag",
    "if",
    "then",
    "else",
    "and",
    "or",
    "not",
    "div",
    "mod",
    "has",
    "len",
];

/// The built-in character sets (§5.1).
pub const CLASS_NAMES: [&str; 5] = ["digit", "upper", "lower", "alpha", "alnum"];

/// Whether `w` is a word of the rule language or a built-in character set:
/// never a name, nor a type parameter of a schema file (§3.1).
pub fn is_rule_word(w: &str) -> bool {
    WORDS.contains(&w) || CLASS_NAMES.contains(&w)
}

pub type E = u32;
pub type P = u32;
pub type B = u32;

/// A name as written, with its place.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Name {
    pub text: String,
    pub pos: usize,
}

/// A number literal of any length (§3.2), possibly negative (`-5` is one literal).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Num {
    pub neg: bool,
    /// Its decimal digits, without `_` or leading zeros (`0` for zero).
    pub digits: String,
}

impl Num {
    /// Its value, if it has at most 38 digits.
    pub fn value(&self) -> Option<i128> {
        let n = self.digits.parse::<i128>().ok().filter(|_| self.digits.len() <= 38)?;
        Some(if self.neg { -n } else { n })
    }

    /// Its value, if its digits fit 64 bits before the minus (§6.5:
    /// `-9223372036854775808` can't be written).
    pub fn as_i64(&self) -> Option<i64> {
        let n = self.digits.parse::<i64>().ok()?;
        Some(if self.neg { -n } else { n })
    }

    /// As decimal text: `-5`.
    pub fn text(&self) -> String {
        if self.neg && self.digits != "0" { format!("-{}", self.digits) } else { self.digits.clone() }
    }
}

/// A literal of a set or a default (§3.3 `literal`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Lit {
    Num(Num),
    Str(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Chain {
    Or,
    And,
    /// `+` and `-`.
    Sum,
    /// `*`, `div` and `mod`.
    Term,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BinOp {
    Add,
    Sub,
    Mul,
    Div,
    Mod,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Expr {
    Num(Num),
    Str(String),
    Var(Name),
    /// `has(x)` with one name.
    Has(Name),
    /// `len(…)`, a function's call, or `has(…)` with anything but one name.
    Call(Name, Vec<E>),
    /// `x ?? d`.
    Default(Name, Lit),
    /// `( e )`: kept, since `(3)` is no literal and parentheses are a level.
    Group(E),
    /// A unary minus that is not a negative literal: `-x`, `-(5)`.
    Neg(E),
    Not(E),
    /// Operands of one precedence level in a row, with the operators between
    /// them (for `Sum` and `Term`): read and kept flat.
    Chain(Chain, Vec<E>, Vec<BinOp>),
    Cmp(CmpOp, E, E),
    InRange(E, E, E),
    InSet(E, Vec<Lit>),
    If(E, E, E),
}

/// A built-in character set.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Builtin {
    Digit,
    Upper,
    Lower,
    Alpha,
    Alnum,
}

impl Builtin {
    pub fn named(w: &str) -> Option<Builtin> {
        Some(match w {
            "digit" => Builtin::Digit,
            "upper" => Builtin::Upper,
            "lower" => Builtin::Lower,
            "alpha" => Builtin::Alpha,
            "alnum" => Builtin::Alnum,
            _ => return None,
        })
    }

    pub fn ranges(self) -> Vec<(u32, u32)> {
        let (d, u, l) = ((48, 57), (65, 90), (97, 122));
        match self {
            Builtin::Digit => vec![d],
            Builtin::Upper => vec![u],
            Builtin::Lower => vec![l],
            Builtin::Alpha => vec![u, l],
            Builtin::Alnum => vec![d, u, l],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Pat {
    /// A quoted string: its code points (`""` is the empty text).
    Lit(Vec<char>),
    /// `"a".."f"`: the ends as written.
    Range(String, String),
    Class(Builtin),
    /// A character set or a named pattern.
    Ref(Name),
    Seq(Vec<P>),
    Alt(Vec<P>),
    Opt(P),
    /// `p*`: one node more than `p` (§7.2), where `p*0..` has two.
    Star(P),
    /// `p*n`, `p*n..m`, `p*n..`: at least, at most (None: no bound);
    /// counts beyond `u128` are its maximum (over the limit in any case).
    Rep(P, u128, Option<u128>),
    /// `( p )`: a level.
    Group(P),
    Cap {
        name: Name,
        body: P,
        range: Option<(E, E)>,
    },
}

/// A binder: `Tag` or `Tag(sub, …)`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Binder {
    pub tag: String,
    pub subs: Vec<Sub>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Sub {
    Skip,
    Name(Name),
    Binder(B),
}

/// The trees of a file's rules.
#[derive(Debug, Clone, Default)]
pub struct Ast {
    pub exprs: Vec<Expr>,
    /// Per expression, the first id of its subtree.
    pub expr_first: Vec<E>,
    pub pats: Vec<Pat>,
    /// Per pattern, the first id of its subtree.
    pub pat_first: Vec<P>,
    pub binders: Vec<Binder>,
}

impl Ast {
    /// The ids of the expression `e` and of everything inside it, inner first.
    pub fn expr_tree(&self, e: E) -> std::ops::RangeInclusive<E> {
        self.expr_first[e as usize]..=e
    }

    /// The ids of the pattern `p` and of everything inside it, inner first.
    pub fn pat_tree(&self, p: P) -> std::ops::RangeInclusive<P> {
        self.pat_first[p as usize]..=p
    }

    pub fn expr(&self, e: E) -> &Expr {
        &self.exprs[e as usize]
    }

    pub fn pat(&self, p: P) -> &Pat {
        &self.pats[p as usize]
    }

    fn add_expr(&mut self, e: Expr) -> E {
        let id = self.exprs.len() as E;
        let first = expr_children(&e).into_iter().map(|c| self.expr_first[c as usize]).min().unwrap_or(id);
        self.exprs.push(e);
        self.expr_first.push(first);
        id
    }

    fn add_pat(&mut self, p: Pat) -> P {
        let id = self.pats.len() as P;
        let first = pat_children(&p).into_iter().map(|c| self.pat_first[c as usize]).min().unwrap_or(id);
        self.pats.push(p);
        self.pat_first.push(first);
        id
    }
}

/// The expressions directly inside `e`, in source order.
pub fn expr_children(e: &Expr) -> Vec<E> {
    match e {
        Expr::Num(_) | Expr::Str(_) | Expr::Var(_) | Expr::Has(_) | Expr::Default(..) => vec![],
        Expr::Call(_, args) => args.clone(),
        Expr::Group(a) | Expr::Neg(a) | Expr::Not(a) | Expr::InSet(a, _) => vec![*a],
        Expr::Chain(_, xs, _) => xs.clone(),
        Expr::Cmp(_, a, b) => vec![*a, *b],
        Expr::InRange(a, b, c) | Expr::If(a, b, c) => vec![*a, *b, *c],
    }
}

/// The patterns directly inside `p` (not the expressions of a capture's range).
pub fn pat_children(p: &Pat) -> Vec<P> {
    match p {
        Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) | Pat::Ref(_) => vec![],
        Pat::Seq(ps) | Pat::Alt(ps) => ps.clone(),
        Pat::Opt(q) | Pat::Star(q) | Pat::Rep(q, ..) | Pat::Group(q) => vec![*q],
        Pat::Cap { body, .. } => vec![*body],
    }
}

/// A condition: `s is p` or an expression, with its message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cond {
    pub test: Test,
    pub otherwise: Option<String>,
    pub pos: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Test {
    Is(Name, P),
    Expr(E),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Clause {
    /// `where Tag(…): conditions`.
    Case { binder: B, conds: Vec<Cond>, pos: usize },
    /// `where tag is p [otherwise "…"]`.
    Tag { pattern: P, otherwise: Option<String>, pos: usize },
}

impl Clause {
    pub fn pos(&self) -> usize {
        match self {
            Clause::Case { pos, .. } | Clause::Tag { pos, .. } => *pos,
        }
    }
}

/// `ok VALUE` or `bad VALUE`.
#[derive(Debug, Clone, PartialEq)]
pub struct Example {
    pub ok: bool,
    pub value: haus::Value,
    pub pos: usize,
}

/// A type's rule (§4), with what the type's definition says about where it stands.
#[derive(Debug, Clone, PartialEq)]
pub struct Rule {
    pub by: String,
    pub clauses: Vec<Clause>,
    pub examples: Vec<Example>,
    /// Where `by` is.
    pub pos: usize,
    /// The tags of the cases written in the variant itself, not copied by a spread.
    pub own_cases: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CharsItem {
    /// One character (a string, checked to be one code point).
    Char(String),
    Range(String, String),
    Set(Name),
}

/// A `chars`, `fn` or `pattern` definition.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Definition {
    Chars { name: Name, items: Vec<CharsItem>, pos: usize },
    Fn { name: Name, params: Vec<Name>, body: E, pos: usize },
    Pattern { name: Name, body: P, conds: Vec<Cond>, pos: usize },
}

impl Definition {
    pub fn name(&self) -> &Name {
        match self {
            Definition::Chars { name, .. } | Definition::Fn { name, .. } | Definition::Pattern { name, .. } => name,
        }
    }

    pub fn pos(&self) -> usize {
        match self {
            Definition::Chars { pos, .. } | Definition::Fn { pos, .. } | Definition::Pattern { pos, .. } => *pos,
        }
    }
}

/// A file's rule language parts other than its types' rules, and the trees of all of them.
#[derive(Debug, Clone, Default)]
pub struct RuleSyntax {
    pub ast: Ast,
    pub definitions: Vec<Definition>,
}

impl RuleSyntax {
    pub fn is_empty(&self) -> bool {
        self.definitions.is_empty() && self.ast.exprs.is_empty() && self.ast.pats.is_empty()
    }
}

// ── reading ──────────────────────────────────────────────────

/// Reads the definition (`chars`, `fn` or `pattern`) at `start` of `text`:
/// it and where the text after it starts.
pub fn read_definition(text: &str, start: usize, ast: &mut Ast) -> Result<(Definition, usize), Fail> {
    let mut p = Reader::new(text, start, ast)?;
    let def = p.definition()?;
    Ok((def, p.cur.start))
}

/// Reads a type's rule at `start` of `text` (at `by`): it and where the text
/// after it starts. `own_cases` are the tags of the cases written in the
/// type's variant itself.
pub fn read_rule(text: &str, start: usize, ast: &mut Ast, own_cases: Vec<String>) -> Result<(Rule, usize), Fail> {
    let mut p = Reader::new(text, start, ast)?;
    let rule = p.rule(own_cases)?;
    Ok((rule, p.cur.start))
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Tok {
    Str(String),
    /// A number's digits, without `_`.
    Num(String),
    /// `[a-z_][A-Za-z0-9_]*`: names and words.
    Low(String),
    /// `[A-Z][A-Za-z0-9_]*`: tags and type names.
    Up(String),
    Sym(&'static str),
    Eof,
}

#[derive(Debug, Clone)]
struct Token {
    tok: Tok,
    start: usize,
    end: usize,
    /// Blanks or a comment stand right before it.
    spaced: bool,
}

const SYMBOLS: [&str; 20] =
    ["..", "??", "<=", ">=", "==", "!=", "(", ")", "{", "}", "<", ">", "=", ",", ":", "|", "?", "*", "+", "-"];

/// The most characters of a number of the rule language, its `_` counted (§3.2).
const MAX_NUMBER: usize = 1000;

fn syntax<T>(pos: usize, reason: impl Into<String>) -> Result<T, Fail> {
    Err((pos, Code::SchemaSyntax, reason.into()))
}

/// The token at or after `i`, after blanks and comments.
fn lex(text: &str, mut i: usize) -> Result<Token, Fail> {
    let b = text.as_bytes();
    let from = i;
    loop {
        match (b.get(i), b.get(i + 1)) {
            (Some(b' ' | b'\t' | b'\n' | b'\r'), _) => i += 1,
            (Some(b'/'), Some(b'/')) => i = b[i..].iter().position(|&c| c == b'\n').map_or(b.len(), |n| i + n),
            (Some(b'/'), Some(b'*')) => {
                i = after_comment(b, i).ok_or((i, Code::UnterminatedComment, "unterminated comment".to_owned()))?
            }
            _ => break,
        }
    }
    let spaced = i > from;
    let token = |tok, end| Ok(Token { tok, start: i, end, spaced });
    let Some(&c) = b.get(i) else { return token(Tok::Eof, i) };
    match c {
        b'"' => {
            let end = after_string(b, i + 1).ok_or((i, Code::UnterminatedString, "unterminated string".to_owned()))?;
            match haus::parse(&text[i..end]).as_deref() {
                Ok([haus::Value::String(s)]) => token(Tok::Str(s.as_str().to_owned()), end),
                Ok(_) => syntax(i, "expected a string"),
                Err(e) => Err((i + e.offset, e.code, e.reason.clone())),
            }
        }
        b'0'..=b'9' => {
            let end = i + b[i..].iter().take_while(|c| c.is_ascii_digit() || **c == b'_').count();
            let raw = &text[i..end];
            // At most 1000 characters, `_` counted, as a number literal of the core (§3.2).
            if raw.len() > MAX_NUMBER {
                let reason = format!("a number of {} characters: at most {MAX_NUMBER}", raw.len());
                return Err((i, Code::NumberTooLong, reason));
            }
            // `0`, or a digit 1–9 then digits with single `_` between digits (§3.2).
            let ok = (raw == "0" || !raw.starts_with('0'))
                && !raw.ends_with('_')
                && !raw.contains("__")
                && !raw.starts_with('_');
            if !ok {
                return syntax(i, format!("{raw} is not a number of the rule language"));
            }
            if b.get(end) == Some(&b'.') && b.get(end + 1) != Some(&b'.') {
                return syntax(end, "a number of the rule language has no fraction");
            }
            token(Tok::Num(raw.replace('_', "")), end)
        }
        c if c.is_ascii_alphabetic() || c == b'_' => {
            let end = i + b[i..].iter().take_while(|c| c.is_ascii_alphanumeric() || **c == b'_').count();
            let word = text[i..end].to_owned();
            token(if c.is_ascii_uppercase() { Tok::Up(word) } else { Tok::Low(word) }, end)
        }
        b'@' => token(Tok::Sym("@"), i + 1),
        _ => match SYMBOLS.iter().find(|s| b[i..].starts_with(s.as_bytes())) {
            Some(s) => token(Tok::Sym(s), i + s.len()),
            None => {
                let ch = text[i..].chars().next().unwrap_or(' ');
                syntax(i, format!("unexpected {}", crate::quote(&ch.to_string())))
            }
        },
    }
}

/// After the `"` that ends the string whose text starts at `i`; None if it is unterminated.
fn after_string(b: &[u8], mut i: usize) -> Option<usize> {
    while let Some(&c) = b.get(i) {
        match c {
            b'\\' => i += 2,
            b'"' => return Some(i + 1),
            b'\n' => return None,
            _ => i += 1,
        }
    }
    None
}

/// After the (nested) block comment starting at `i`.
fn after_comment(b: &[u8], mut i: usize) -> Option<usize> {
    let mut depth = 0usize;
    loop {
        let rest = b.get(i..)?;
        if rest.starts_with(b"/*") {
            depth += 1;
            i += 2;
        } else if rest.starts_with(b"*/") {
            depth -= 1;
            i += 2;
            if depth == 0 {
                return Some(i);
            }
        } else if rest.is_empty() {
            return None;
        } else {
            i += 1;
        }
    }
}

/// What the machine reads next, by grammar rule (§3.3).
#[derive(Clone, Copy)]
enum Want {
    Expr,
    Disj,
    Conj,
    Neg,
    Sum,
    Term,
    Unary,
    Pattern,
    Seq,
    Rep,
    Prim,
}

/// A rule half read: what is read of it, and what comes next.
enum Frame {
    If { stage: u8, cond: E, then: E },
    Disj(Vec<E>),
    Conj(Vec<E>),
    Not,
    Neg,
    Cmp,
    CmpRight { op: CmpOp, left: E },
    InRange { left: E, lo: Option<E> },
    Sum(Vec<E>, Vec<BinOp>),
    Term(Vec<E>, Vec<BinOp>),
    Paren,
    Call { name: Name, args: Vec<E>, level: bool },
    Alt(Vec<P>),
    Seq(Vec<P>),
    Suffix,
    Group,
    Cap { name: Name, body: Option<P>, lo: Option<E> },
}

impl Frame {
    /// Whether the frame is a level of nesting, as §7.5 counts them before inlining.
    fn level(&self) -> bool {
        match self {
            Frame::If { .. } | Frame::Not | Frame::Neg | Frame::Paren | Frame::Group | Frame::Cap { .. } => true,
            Frame::Call { level, .. } => *level,
            _ => false,
        }
    }
}

enum Step {
    Start(Want),
    Done(u32),
}

struct Reader<'s, 'a> {
    text: &'s str,
    cur: Token,
    ahead: Option<Token>,
    ast: &'a mut Ast,
    frames: Vec<Frame>,
    depth: u32,
}

/// Words after which a clause's conditions end, after a comma (§3.3).
const CLAUSE_END: [&str; 3] = ["where", "ok", "bad"];
/// Words after which a named pattern's conditions end, after a comma.
const PATTERN_END: [&str; 5] = ["type", "fn", "pattern", "chars", "import"];

impl<'s, 'a> Reader<'s, 'a> {
    fn new(text: &'s str, start: usize, ast: &'a mut Ast) -> Result<Reader<'s, 'a>, Fail> {
        Ok(Reader { text, cur: lex(text, start)?, ahead: None, ast, frames: vec![], depth: 0 })
    }

    fn bump(&mut self) -> Result<Token, Fail> {
        let next = match self.ahead.take() {
            Some(t) => t,
            None => lex(self.text, self.cur.end)?,
        };
        Ok(std::mem::replace(&mut self.cur, next))
    }

    fn peek2(&mut self) -> Result<&Tok, Fail> {
        if self.ahead.is_none() {
            self.ahead = Some(lex(self.text, self.cur.end)?);
        }
        Ok(&self.ahead.as_ref().map_or(&self.cur, |t| t).tok)
    }

    /// Goes on reading at `pos`.
    fn reset(&mut self, pos: usize) -> Result<(), Fail> {
        self.cur = lex(self.text, pos)?;
        self.ahead = None;
        Ok(())
    }

    fn pos(&self) -> usize {
        self.cur.start
    }

    fn is_sym(&self, s: &str) -> bool {
        matches!(self.cur.tok, Tok::Sym(x) if x == s)
    }

    fn is_word(&self, w: &str) -> bool {
        matches!(&self.cur.tok, Tok::Low(x) if x == w)
    }

    fn eat_sym(&mut self, s: &str) -> Result<bool, Fail> {
        match self.is_sym(s) {
            true => self.bump().map(|_| true),
            false => Ok(false),
        }
    }

    fn eat_word(&mut self, w: &str) -> Result<bool, Fail> {
        match self.is_word(w) {
            true => self.bump().map(|_| true),
            false => Ok(false),
        }
    }

    fn fail<T>(&self, what: &str) -> Result<T, Fail> {
        let found = match &self.cur.tok {
            Tok::Eof => "end of file".to_owned(),
            Tok::Str(_) => "a string".to_owned(),
            Tok::Num(n) => n.clone(),
            Tok::Low(w) | Tok::Up(w) => format!("'{}'", crate::quote(w)),
            Tok::Sym(s) => format!("'{s}'"),
        };
        syntax(self.pos(), format!("expected {what}, found {found}"))
    }

    fn sym(&mut self, s: &str) -> Result<(), Fail> {
        if self.is_sym(s) { self.bump().map(|_| ()) } else { self.fail(&format!("'{s}'")) }
    }

    fn word(&mut self, w: &str) -> Result<(), Fail> {
        if self.is_word(w) { self.bump().map(|_| ()) } else { self.fail(&format!("'{w}'")) }
    }

    /// The next token follows the previous one without a blank.
    fn glued(&self, what: &str) -> Result<(), Fail> {
        match self.cur.spaced {
            true => syntax(self.pos(), format!("no blank is allowed inside {what}")),
            false => Ok(()),
        }
    }

    /// A name (§3.1): not `_`, a word, `import` or a built-in character set.
    fn name(&mut self) -> Result<Name, Fail> {
        match &self.cur.tok {
            Tok::Low(w) if w == "_" || w == "import" || is_rule_word(w) => {
                syntax(self.pos(), format!("{} is not a name: it is reserved", crate::quote(w)))
            }
            Tok::Low(w) => {
                let name = Name { text: w.clone(), pos: self.pos() };
                self.bump()?;
                Ok(name)
            }
            _ => self.fail("a name"),
        }
    }

    fn string(&mut self) -> Result<String, Fail> {
        match &self.cur.tok {
            Tok::Str(s) => {
                let s = s.clone();
                self.bump()?;
                Ok(s)
            }
            _ => self.fail("a string"),
        }
    }

    fn up(&mut self) -> Result<String, Fail> {
        match &self.cur.tok {
            Tok::Up(w) => {
                let w = w.clone();
                self.bump()?;
                Ok(w)
            }
            _ => self.fail("a tag"),
        }
    }

    fn nat(&mut self) -> Result<String, Fail> {
        match &self.cur.tok {
            Tok::Num(n) => {
                let n = n.clone();
                self.bump()?;
                Ok(n)
            }
            _ => self.fail("a number"),
        }
    }

    /// `literal ::= "-"? nat | basic_string`: a negative literal is one token (§3.2).
    fn literal(&mut self) -> Result<Lit, Fail> {
        match &self.cur.tok {
            Tok::Str(_) => self.string().map(Lit::Str),
            Tok::Sym("-") => {
                self.bump()?;
                self.glued("a negative literal")?;
                Ok(Lit::Num(Num { neg: true, digits: self.nat()? }))
            }
            _ => Ok(Lit::Num(Num { neg: false, digits: self.nat()? })),
        }
    }

    // ── definitions ─────────────────────────────────────────────

    fn definition(&mut self) -> Result<Definition, Fail> {
        let pos = self.pos();
        if self.eat_word("fn")? {
            let name = self.name()?;
            self.sym("(")?;
            let mut params = vec![];
            if !self.eat_sym(")")? {
                params.push(self.name()?);
                while self.eat_sym(",")? {
                    params.push(self.name()?);
                }
                self.sym(")")?;
            }
            self.sym("=")?;
            let body = self.run(Want::Expr)?;
            Ok(Definition::Fn { name, params, body, pos })
        } else if self.eat_word("pattern")? {
            let name = self.name()?;
            self.sym("=")?;
            let body = self.run(Want::Pattern)?;
            let conds = match self.eat_word("where")? {
                true => self.conds(&PATTERN_END, true)?,
                false => vec![],
            };
            Ok(Definition::Pattern { name, body, conds, pos })
        } else if self.eat_word("chars")? {
            let name = self.name()?;
            self.sym("=")?;
            let mut items = vec![self.chars_item()?];
            while self.eat_sym("|")? {
                items.push(self.chars_item()?);
            }
            Ok(Definition::Chars { name, items, pos })
        } else {
            self.fail("'chars', 'fn' or 'pattern'")
        }
    }

    fn chars_item(&mut self) -> Result<CharsItem, Fail> {
        match &self.cur.tok {
            Tok::Str(_) => match self.char_range()? {
                (lo, None) => Ok(CharsItem::Char(lo)),
                (lo, Some(hi)) => Ok(CharsItem::Range(lo, hi)),
            },
            Tok::Low(w) if Builtin::named(w).is_some() => {
                let name = Name { text: w.clone(), pos: self.pos() };
                self.bump()?;
                Ok(CharsItem::Set(name))
            }
            Tok::Low(_) => self.name().map(CharsItem::Set),
            _ => self.fail("a character, a range or a character set"),
        }
    }

    /// `"a"` or `"a".."f"`, without blanks inside the range.
    fn char_range(&mut self) -> Result<(String, Option<String>), Fail> {
        let lo = self.string()?;
        if !self.is_sym("..") {
            return Ok((lo, None));
        }
        self.glued("a range")?;
        self.bump()?;
        self.glued("a range")?;
        Ok((lo, Some(self.string()?)))
    }

    /// `by "…" clause* example+`.
    fn rule(&mut self, own_cases: Vec<String>) -> Result<Rule, Fail> {
        let pos = self.pos();
        self.word("by")?;
        let by = self.string()?;
        let mut clauses = vec![];
        while self.is_word("where") {
            let pos = self.pos();
            self.bump()?;
            if self.eat_word("tag")? {
                self.word("is")?;
                let pattern = self.run(Want::Pattern)?;
                let otherwise = self.otherwise()?;
                clauses.push(Clause::Tag { pattern, otherwise, pos });
            } else {
                let binder = self.binder()?;
                self.sym(":")?;
                let conds = self.conds(&CLAUSE_END, false)?;
                clauses.push(Clause::Case { binder, conds, pos });
            }
        }
        let mut examples = vec![];
        while self.is_word("ok") || self.is_word("bad") {
            let pos = self.pos();
            let ok = self.is_word("ok");
            let end = self.cur.end;
            let (value, _) = self.example(end)?;
            examples.push(Example { ok, value, pos });
            // `ok A, B`: each value one example, no comma after the last (§3.3, §4.4).
            while self.is_sym(",") {
                let end = self.cur.end;
                let (value, pos) = self.example(end)?;
                examples.push(Example { ok, value, pos });
            }
        }
        if examples.is_empty() {
            return self.fail("an example: ok VALUE or bad VALUE");
        }
        Ok(Rule { by, clauses, examples, pos, own_cases })
    }

    fn otherwise(&mut self) -> Result<Option<String>, Fail> {
        match self.eat_word("otherwise")? {
            true => self.string().map(Some),
            false => Ok(None),
        }
    }

    /// `cond (, cond)* [,]`: after a comma, the conditions end before one of `end`.
    fn conds(&mut self, end: &[&str], pattern: bool) -> Result<Vec<Cond>, Fail> {
        let mut out = vec![self.cond()?];
        while self.eat_sym(",")? {
            let stop = matches!(&self.cur.tok, Tok::Low(w) if end.contains(&w.as_str()))
                || (pattern && (self.is_sym("@") || self.cur.tok == Tok::Eof));
            if stop {
                break;
            }
            out.push(self.cond()?);
        }
        Ok(out)
    }

    fn cond(&mut self) -> Result<Cond, Fail> {
        let pos = self.pos();
        let is = matches!(self.cur.tok, Tok::Low(_)) && *self.peek2()? == Tok::Low("is".into());
        let test = match is {
            true => {
                let name = self.name()?;
                self.bump()?;
                Test::Is(name, self.run(Want::Pattern)?)
            }
            false => Test::Expr(self.run(Want::Expr)?),
        };
        Ok(Cond { test, otherwise: self.otherwise()?, pos })
    }

    /// `Tag` or `Tag(sub, …)`, nested binders read without recursion.
    fn binder(&mut self) -> Result<B, Fail> {
        // Each binder being read: its tag and the subs so far.
        let mut stack: Vec<(String, Vec<Sub>)> = vec![];
        let mut tag = self.up()?;
        loop {
            // A tag was read: with parentheses its binder opens, without it is done.
            let mut done = match self.eat_sym("(")? {
                true => {
                    if stack.len() as u32 >= MAX_TEXT_DEPTH {
                        return Err((self.pos(), Code::RuleTooLarge, "binders nested too deep to read".into()));
                    }
                    stack.push((tag, vec![]));
                    None
                }
                false => Some(self.add_binder(tag, vec![])),
            };
            loop {
                if let Some(b) = done.take() {
                    let Some((_, subs)) = stack.last_mut() else { return Ok(b) };
                    subs.push(Sub::Binder(b));
                    done = self.after_sub(&mut stack)?;
                    if done.is_some() {
                        continue;
                    }
                }
                // A sub, after `(` or `,`.
                let sub = match &self.cur.tok {
                    Tok::Low(w) if w == "_" => {
                        self.bump()?;
                        Sub::Skip
                    }
                    Tok::Up(_) => {
                        tag = self.up()?;
                        break;
                    }
                    _ => Sub::Name(self.name()?),
                };
                stack.last_mut().expect("inside a binder").1.push(sub);
                done = self.after_sub(&mut stack)?;
            }
        }
    }

    /// After a sub of the innermost binder being read: `)`, which closes it
    /// (the binder made), or `,` before the next sub (None).
    fn after_sub(&mut self, stack: &mut Vec<(String, Vec<Sub>)>) -> Result<Option<B>, Fail> {
        if self.eat_sym(")")? {
            let (tag, subs) = stack.pop().expect("inside a binder");
            return Ok(Some(self.add_binder(tag, subs)));
        }
        self.sym(",")?;
        Ok(None)
    }

    fn add_binder(&mut self, tag: String, subs: Vec<Sub>) -> B {
        self.ast.binders.push(Binder { tag, subs });
        (self.ast.binders.len() - 1) as B
    }

    /// The example value after `ok`, `bad` or a comma (which ends at `from`): a
    /// haus value, read by the data parser (§3.3), and where it starts.
    fn example(&mut self, from: usize) -> Result<(haus::Value, usize), Fail> {
        let b = self.text.as_bytes();
        let mut start = from;
        loop {
            match (b.get(start), b.get(start + 1)) {
                (Some(b' ' | b'\t' | b'\n' | b'\r'), _) => start += 1,
                (Some(b'/'), Some(b'/')) => {
                    start = b[start..].iter().position(|&c| c == b'\n').map_or(b.len(), |n| start + n)
                }
                (Some(b'/'), Some(b'*')) => {
                    start = after_comment(b, start).ok_or((
                        start,
                        Code::UnterminatedComment,
                        "unterminated comment".to_owned(),
                    ))?
                }
                _ => break,
            }
        }
        let missing = match b.get(from - 1) {
            Some(b',') => "expected an example value after the comma (no comma after an example's last value)",
            _ => "expected an example value",
        };
        let end = value_end(b, start).ok_or((start, Code::SchemaSyntax, missing.to_owned()))?;
        let value = match haus::parse(&self.text[start..end]) {
            Ok(mut values) if values.len() == 1 => values.swap_remove(0),
            Ok(_) => return syntax(start, "expected one example value"),
            Err(e) => return syntax(start + e.offset, format!("the example is not a haus value: {}", e.reason)),
        };
        self.reset(end)?;
        Ok((value, start))
    }

    // ── patterns and expressions ────────────────────────────────

    /// Reads a pattern or an expression with an explicit stack.
    fn run(&mut self, want: Want) -> Result<u32, Fail> {
        let base = self.frames.len();
        let mut step = Step::Start(want);
        loop {
            step = match step {
                Step::Start(w) => self.start(w)?,
                Step::Done(v) if self.frames.len() == base => return Ok(v),
                Step::Done(v) => {
                    let f = self.frames.pop().expect("a frame above the base");
                    if f.level() {
                        self.depth -= 1;
                    }
                    self.resume(f, v)?
                }
            };
        }
    }

    fn push(&mut self, f: Frame) -> Result<(), Fail> {
        if f.level() {
            self.depth += 1;
            if self.depth > MAX_TEXT_DEPTH {
                let reason = format!("nested more than {MAX_TEXT_DEPTH} levels deep");
                return Err((self.pos(), Code::RuleTooLarge, reason));
            }
        }
        self.frames.push(f);
        Ok(())
    }

    fn expr(&mut self, e: Expr) -> Step {
        Step::Done(self.ast.add_expr(e))
    }

    fn pat(&mut self, p: Pat) -> Step {
        Step::Done(self.ast.add_pat(p))
    }

    fn start(&mut self, want: Want) -> Result<Step, Fail> {
        Ok(match want {
            Want::Expr if self.is_word("if") => {
                self.bump()?;
                self.push(Frame::If { stage: 0, cond: 0, then: 0 })?;
                Step::Start(Want::Expr)
            }
            Want::Expr => Step::Start(Want::Disj),
            Want::Disj => {
                self.push(Frame::Disj(vec![]))?;
                Step::Start(Want::Conj)
            }
            Want::Conj => {
                self.push(Frame::Conj(vec![]))?;
                Step::Start(Want::Neg)
            }
            Want::Neg if self.is_word("not") => {
                self.bump()?;
                self.push(Frame::Not)?;
                Step::Start(Want::Neg)
            }
            Want::Neg => {
                self.push(Frame::Cmp)?;
                Step::Start(Want::Sum)
            }
            Want::Sum => {
                self.push(Frame::Sum(vec![], vec![]))?;
                Step::Start(Want::Term)
            }
            Want::Term => {
                self.push(Frame::Term(vec![], vec![]))?;
                Step::Start(Want::Unary)
            }
            Want::Unary => self.unary()?,
            Want::Pattern => {
                self.push(Frame::Alt(vec![]))?;
                Step::Start(Want::Seq)
            }
            Want::Seq => {
                self.push(Frame::Seq(vec![]))?;
                Step::Start(Want::Rep)
            }
            Want::Rep => {
                self.push(Frame::Suffix)?;
                Step::Start(Want::Prim)
            }
            Want::Prim => self.prim()?,
        })
    }

    fn unary(&mut self) -> Result<Step, Fail> {
        let pos = self.pos();
        Ok(match self.cur.tok.clone() {
            // `-5` is one literal (one node, no level); `-x` and `-(5)` are a unary minus.
            Tok::Sym("-") if matches!(self.peek2()?, Tok::Num(_)) => {
                self.bump()?;
                let digits = self.nat()?;
                self.expr(Expr::Num(Num { neg: true, digits }))
            }
            Tok::Sym("-") => {
                self.bump()?;
                self.push(Frame::Neg)?;
                Step::Start(Want::Unary)
            }
            Tok::Num(digits) => {
                self.bump()?;
                self.expr(Expr::Num(Num { neg: false, digits }))
            }
            Tok::Str(s) => {
                self.bump()?;
                self.expr(Expr::Str(s))
            }
            Tok::Sym("(") => {
                self.bump()?;
                self.push(Frame::Paren)?;
                Step::Start(Want::Expr)
            }
            Tok::Low(w) if (w == "len" || w == "has") && *self.peek2()? == Tok::Sym("(") => {
                self.bump()?;
                self.bump()?;
                // `len(…)` is a level with its argument, `has(x)` none (§7.5).
                self.call(Name { text: w.clone(), pos }, w == "len")?
            }
            Tok::Low(_) => {
                let name = self.name()?;
                if self.eat_sym("(")? {
                    self.call(name, true)?
                } else if self.eat_sym("??")? {
                    let d = self.literal()?;
                    self.expr(Expr::Default(name, d))
                } else {
                    self.expr(Expr::Var(name))
                }
            }
            _ => return self.fail("an expression"),
        })
    }

    /// After `name(`: the arguments, then `)`.
    fn call(&mut self, name: Name, level: bool) -> Result<Step, Fail> {
        if self.eat_sym(")")? {
            return Ok(self.expr(Expr::Call(name, vec![])));
        }
        self.push(Frame::Call { name, args: vec![], level })?;
        Ok(Step::Start(Want::Expr))
    }

    /// Whether the next token can start a part of a pattern (§3.3): a string, `(`, `{`, or a `pname`.
    fn starts_part(&self) -> bool {
        match &self.cur.tok {
            Tok::Str(_) | Tok::Sym("(") | Tok::Sym("{") => true,
            Tok::Low(w) => w != "_" && w != "import" && !WORDS.contains(&w.as_str()),
            _ => false,
        }
    }

    fn prim(&mut self) -> Result<Step, Fail> {
        let pos = self.pos();
        Ok(match self.cur.tok.clone() {
            Tok::Str(_) => match self.char_range()? {
                (lo, None) => self.pat(Pat::Lit(lo.chars().collect())),
                (lo, Some(hi)) => self.pat(Pat::Range(lo, hi)),
            },
            Tok::Low(w) if Builtin::named(&w).is_some() => {
                self.bump()?;
                self.pat(Pat::Class(Builtin::named(&w).expect("a built-in set")))
            }
            Tok::Low(w) if self.starts_part() => {
                self.bump()?;
                self.pat(Pat::Ref(Name { text: w, pos }))
            }
            Tok::Sym("(") => {
                self.bump()?;
                self.push(Frame::Group)?;
                Step::Start(Want::Pattern)
            }
            Tok::Sym("{") => {
                self.bump()?;
                let name = self.name()?;
                self.sym(":")?;
                self.push(Frame::Cap { name, body: None, lo: None })?;
                Step::Start(Want::Pattern)
            }
            _ => return self.fail("a pattern"),
        })
    }

    /// A count of a repetition: a number right after `*` or `..`, of any length.
    fn count(&mut self) -> Result<u128, Fail> {
        self.glued("a repetition")?;
        let digits = self.nat()?;
        Ok(digits.parse::<u128>().unwrap_or(u128::MAX))
    }

    fn resume(&mut self, f: Frame, v: u32) -> Result<Step, Fail> {
        Ok(match f {
            Frame::If { stage: 0, .. } => {
                self.word("then")?;
                self.push(Frame::If { stage: 1, cond: v, then: 0 })?;
                Step::Start(Want::Expr)
            }
            Frame::If { stage: 1, cond, .. } => {
                self.word("else")?;
                self.push(Frame::If { stage: 2, cond, then: v })?;
                Step::Start(Want::Expr)
            }
            Frame::If { cond, then, .. } => self.expr(Expr::If(cond, then, v)),
            Frame::Disj(mut xs) => {
                xs.push(v);
                match self.eat_word("or")? {
                    true => {
                        self.push(Frame::Disj(xs))?;
                        Step::Start(Want::Conj)
                    }
                    false => self.chain(Chain::Or, xs, vec![]),
                }
            }
            Frame::Conj(mut xs) => {
                xs.push(v);
                match self.eat_word("and")? {
                    true => {
                        self.push(Frame::Conj(xs))?;
                        Step::Start(Want::Neg)
                    }
                    false => self.chain(Chain::And, xs, vec![]),
                }
            }
            Frame::Not => self.expr(Expr::Not(v)),
            Frame::Neg => self.expr(Expr::Neg(v)),
            Frame::Cmp => {
                let op = match &self.cur.tok {
                    Tok::Sym("==") => Some(CmpOp::Eq),
                    Tok::Sym("!=") => Some(CmpOp::Ne),
                    Tok::Sym("<") => Some(CmpOp::Lt),
                    Tok::Sym("<=") => Some(CmpOp::Le),
                    Tok::Sym(">") => Some(CmpOp::Gt),
                    Tok::Sym(">=") => Some(CmpOp::Ge),
                    _ => None,
                };
                if let Some(op) = op {
                    self.bump()?;
                    self.push(Frame::CmpRight { op, left: v })?;
                    return Ok(Step::Start(Want::Sum));
                }
                if !self.eat_word("in")? {
                    return Ok(Step::Done(v));
                }
                if self.eat_sym("{")? {
                    let mut set = vec![self.literal()?];
                    while self.eat_sym(",")? {
                        set.push(self.literal()?);
                    }
                    self.sym("}")?;
                    return Ok(self.expr(Expr::InSet(v, set)));
                }
                self.push(Frame::InRange { left: v, lo: None })?;
                Step::Start(Want::Sum)
            }
            Frame::CmpRight { op, left } => self.expr(Expr::Cmp(op, left, v)),
            Frame::InRange { left, lo: None } => {
                self.sym("..")?;
                self.push(Frame::InRange { left, lo: Some(v) })?;
                Step::Start(Want::Sum)
            }
            Frame::InRange { left, lo: Some(lo) } => self.expr(Expr::InRange(left, lo, v)),
            Frame::Sum(mut xs, mut ops) => {
                xs.push(v);
                let op = match &self.cur.tok {
                    Tok::Sym("+") => Some(BinOp::Add),
                    Tok::Sym("-") => Some(BinOp::Sub),
                    _ => None,
                };
                match op {
                    Some(op) => {
                        self.bump()?;
                        ops.push(op);
                        self.push(Frame::Sum(xs, ops))?;
                        Step::Start(Want::Term)
                    }
                    None => self.chain(Chain::Sum, xs, ops),
                }
            }
            Frame::Term(mut xs, mut ops) => {
                xs.push(v);
                let op = match &self.cur.tok {
                    Tok::Sym("*") => Some(BinOp::Mul),
                    Tok::Low(w) if w == "div" => Some(BinOp::Div),
                    Tok::Low(w) if w == "mod" => Some(BinOp::Mod),
                    _ => None,
                };
                match op {
                    Some(op) => {
                        self.bump()?;
                        ops.push(op);
                        self.push(Frame::Term(xs, ops))?;
                        Step::Start(Want::Unary)
                    }
                    None => self.chain(Chain::Term, xs, ops),
                }
            }
            Frame::Paren => {
                self.sym(")")?;
                self.expr(Expr::Group(v))
            }
            Frame::Call { name, mut args, level } => {
                args.push(v);
                if self.eat_sym(",")? {
                    self.push(Frame::Call { name, args, level })?;
                    return Ok(Step::Start(Want::Expr));
                }
                self.sym(")")?;
                match (name.text.as_str(), args.as_slice()) {
                    // `has(x)`: one node, its name in place of the argument read.
                    ("has", [a]) if matches!(self.ast.expr(*a), Expr::Var(_)) => {
                        let Expr::Var(x) = self.ast.exprs[*a as usize].clone() else { unreachable!() };
                        self.ast.exprs[*a as usize] = Expr::Has(x);
                        Step::Done(*a)
                    }
                    _ => self.expr(Expr::Call(name, args)),
                }
            }
            Frame::Alt(mut ps) => {
                ps.push(v);
                match self.eat_sym("|")? {
                    true => {
                        self.push(Frame::Alt(ps))?;
                        Step::Start(Want::Seq)
                    }
                    false if ps.len() == 1 => Step::Done(ps[0]),
                    false => self.pat(Pat::Alt(ps)),
                }
            }
            Frame::Seq(mut ps) => {
                ps.push(v);
                match self.starts_part() {
                    true => {
                        self.push(Frame::Seq(ps))?;
                        Step::Start(Want::Rep)
                    }
                    false if ps.len() == 1 => Step::Done(ps[0]),
                    false => self.pat(Pat::Seq(ps)),
                }
            }
            Frame::Suffix => {
                if !self.is_sym("?") && !self.is_sym("*") {
                    return Ok(Step::Done(v));
                }
                self.glued("a repetition")?;
                if self.eat_sym("?")? {
                    return Ok(self.pat(Pat::Opt(v)));
                }
                self.bump()?;
                if !matches!(self.cur.tok, Tok::Num(_)) {
                    return Ok(self.pat(Pat::Star(v)));
                }
                let n = self.count()?;
                if !self.is_sym("..") {
                    return Ok(self.pat(Pat::Rep(v, n, Some(n))));
                }
                self.glued("a repetition")?;
                self.bump()?;
                if !matches!(self.cur.tok, Tok::Num(_)) {
                    return Ok(self.pat(Pat::Rep(v, n, None)));
                }
                let m = self.count()?;
                self.pat(Pat::Rep(v, n, Some(m)))
            }
            Frame::Group => {
                self.sym(")")?;
                self.pat(Pat::Group(v))
            }
            Frame::Cap { name, body: None, .. } => {
                if self.eat_word("in")? {
                    self.push(Frame::Cap { name, body: Some(v), lo: None })?;
                    return Ok(Step::Start(Want::Sum));
                }
                self.sym("}")?;
                self.pat(Pat::Cap { name, body: v, range: None })
            }
            Frame::Cap { name, body: Some(body), lo: None } => {
                self.sym("..")?;
                self.push(Frame::Cap { name, body: Some(body), lo: Some(v) })?;
                Step::Start(Want::Sum)
            }
            Frame::Cap { name, body: Some(body), lo: Some(lo) } => {
                self.sym("}")?;
                self.pat(Pat::Cap { name, body, range: Some((lo, v)) })
            }
        })
    }

    /// One operand stays itself; more are a chain.
    fn chain(&mut self, kind: Chain, mut xs: Vec<E>, ops: Vec<BinOp>) -> Step {
        match xs.len() {
            1 => Step::Done(xs.swap_remove(0)),
            _ => self.expr(Expr::Chain(kind, xs, ops)),
        }
    }
}

/// Where the haus value starting at `i` ends (spec/grammar.ebnf `value`): a
/// string, bytes, a number, an array, a record, or a tag with its payload
/// (only spaces and tabs between them). None if no value starts there. The
/// data parser reads the text up to there, and says what is wrong with it.
fn value_end(b: &[u8], i: usize) -> Option<usize> {
    let word_end = |i: usize| i + b[i..].iter().take_while(|c| c.is_ascii_alphanumeric() || **c == b'_').count();
    match *b.get(i)? {
        b'"' if b[i..].starts_with(b"\"\"\"") => after_block_string(b, i + 3).or(Some(b.len())),
        b'"' => Some(after_string(b, i + 1).unwrap_or(b.len())),
        b'x' if b.get(i + 1) == Some(&b'"') => Some(after_string(b, i + 2).unwrap_or(b.len())),
        b'[' | b'{' => Some(closing(b, i).map_or(b.len(), |end| end + 1)),
        b'-' | b'0'..=b'9' => {
            let hex = b[i..].starts_with(b"0x") || b[i..].starts_with(b"-0x");
            let mut end = i + 1;
            while let Some(&c) = b.get(end) {
                let sign = matches!(c, b'+' | b'-') && !hex && matches!(b[end - 1], b'e' | b'E');
                if !(c.is_ascii_alphanumeric() || c == b'_' || c == b'.' || sign) {
                    break;
                }
                end += 1;
            }
            Some(end)
        }
        c if c.is_ascii_uppercase() => {
            let end = word_end(i);
            let after = end + b[end..].iter().take_while(|c| matches!(c, b' ' | b'\t')).count();
            match b.get(after) {
                Some(b'(' | b'{') => Some(closing(b, after).map_or(b.len(), |close| close + 1)),
                _ => Some(end),
            }
        }
        _ => None,
    }
}

/// The bracket that closes the one at `i`, skipping strings and comments.
fn closing(b: &[u8], i: usize) -> Option<usize> {
    let mut depth = 0usize;
    let mut k = i;
    while let Some(&c) = b.get(k) {
        k = match c {
            b'(' | b'[' | b'{' => {
                depth += 1;
                k + 1
            }
            b')' | b']' | b'}' => {
                depth = depth.checked_sub(1)?;
                if depth == 0 {
                    return Some(k);
                }
                k + 1
            }
            b'"' if b[k..].starts_with(b"\"\"\"") => after_block_string(b, k + 3)?,
            b'"' => after_string(b, k + 1)?,
            b'/' if b[k..].starts_with(b"//") => k + b[k..].iter().position(|&c| c == b'\n')?,
            b'/' if b[k..].starts_with(b"/*") => after_comment(b, k)?,
            _ => k + 1,
        };
    }
    None
}

fn after_block_string(b: &[u8], mut i: usize) -> Option<usize> {
    loop {
        match b.get(i)? {
            b'\\' => i += 2,
            b'"' if b[i..].starts_with(b"\"\"\"") => return Some(i + 3),
            _ => i += 1,
        }
    }
}

/// A capture, parameter or binder named like a character set, named pattern
/// or function of the file, also one defined after it: `schema-syntax`,
/// checked once the whole file is read (§3.1). The first in source order.
pub fn name_clash(rules: &RuleSyntax) -> Option<Fail> {
    let defs: std::collections::HashSet<&str> = rules.definitions.iter().map(|d| d.name().text.as_str()).collect();
    let captures = rules.ast.pats.iter().filter_map(|p| match p {
        Pat::Cap { name, .. } => Some(name),
        _ => None,
    });
    let binders = rules.ast.binders.iter().flat_map(|b| {
        b.subs.iter().filter_map(|s| match s {
            Sub::Name(n) => Some(n),
            _ => None,
        })
    });
    let params = rules.definitions.iter().flat_map(|d| match d {
        Definition::Fn { params, .. } => params.as_slice(),
        _ => &[],
    });
    let clash =
        captures.chain(binders).chain(params).filter(|n| defs.contains(n.text.as_str())).min_by_key(|n| n.pos)?;
    let reason = format!("{} names a definition, so it can't name a capture, parameter or binder", clash.text);
    Some((clash.pos, Code::SchemaSyntax, reason))
}
