//! The rule language's syntax (spec/rules.md §3): its trees, and the reader
//! the schema file's parser calls where a rule language part stands (a
//! `chars`, `fn` or `pattern` definition, or a type's rule after `by`).
//!
//! Patterns, expressions and binders are kept in arenas, each node after the
//! nodes inside it, so a node's subtree is the run of ids that ends at it:
//! every pass over a tree is a loop over that run, with no recursion, however
//! deep the text nests. The reader is a stack machine: it reads text nested
//! up to [`MAX_NESTING`] levels, and operator chains of any length, without
//! recursing per level or per operator (§7.6).

use crate::lexical::{blanks, string, value_end};
use crate::syntax::Fail;
use haus::ErrorCode as Code;
use haus::rules::CmpOp;
use std::sync::Arc;

/// The most levels a pattern, an expression or a binder nests, as it is
/// written (§7.6); deeper is `rule-too-large`.
pub const MAX_NESTING: u32 = 128;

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
    /// Its decimal digits before the point, without `_` or leading zeros (`0` for zero).
    pub digits: String,
    /// The digits after the point, without `_`, if it has a fraction.
    pub fraction: Option<String>,
}

impl Num {
    /// Its value, if it is an integer that fits 64 bits before the minus (§6.5:
    /// `-9223372036854775808` can't be written).
    pub fn as_i64(&self) -> Option<i64> {
        let n = self.digits.parse::<i64>().ok().filter(|_| self.fraction.is_none())?;
        Some(if self.neg { -n } else { n })
    }

    /// Its value, if it is an integer of 64 bits: an element of a set, -2^63 too (§6.5).
    pub fn as_element(&self) -> Option<i64> {
        let sign = if self.neg { "-" } else { "" };
        format!("{sign}{}", self.digits).parse().ok().filter(|_| self.fraction.is_none())
    }

    /// Whether it is an integer of at most `max` in magnitude.
    pub fn at_most(&self, max: i64) -> bool {
        self.as_i64().is_some_and(|n| -max <= n && n <= max)
    }

    /// As decimal text: `-5`, `273.15`.
    pub fn text(&self) -> String {
        let sign = if self.neg { "-" } else { "" };
        match &self.fraction {
            Some(fraction) => format!("{sign}{}.{fraction}", self.digits),
            None => format!("{sign}{}", self.digits),
        }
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
    /// `p*n`, `p*n..m`, `p*n..`: at least, at most (None: no bound); a count
    /// beyond `u64` is its maximum (its cost is over the budget in any case,
    /// unless it is of no use).
    Rep {
        body: P,
        least: u64,
        most: Option<u64>,
        /// `m` is below `n`.
        reversed: bool,
    },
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
        Pat::Opt(q) | Pat::Star(q) | Pat::Group(q) => vec![*q],
        Pat::Rep { body, .. } | Pat::Cap { body, .. } => vec![*body],
    }
}

/// A condition: `s is p` or an expression, with its message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cond {
    pub test: Test,
    pub otherwise: Option<Arc<str>>,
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
    Tag { pattern: P, otherwise: Option<Arc<str>>, pos: usize },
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
/// after it starts.
pub fn read_rule(text: &str, start: usize, ast: &mut Ast) -> Result<(Rule, usize), Fail> {
    let mut p = Reader::new(text, start, ast)?;
    let rule = p.rule()?;
    Ok((rule, p.cur.start))
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Tok {
    Str(String),
    /// A string with a mistake, which is said where a string may stand: before
    /// that comes what is wrong with its place (`"a""\q"` lacks a blank).
    BadStr(Fail),
    /// A number, without `_`: its digits, and those after the point if it has one.
    Num(String, Option<String>),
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

/// The mistakes in comments, whitespace and strings (core §4), and those
/// beyond a default limit (core §7), whose codes an example keeps (§8.1).
const KEPT: [Code; 16] = [
    Code::NumberTooLong,
    Code::ExponentTooLarge,
    Code::NestingTooDeep,
    Code::StraySlash,
    Code::LoneCarriageReturn,
    Code::UnterminatedComment,
    Code::ControlCharacter,
    Code::BidiControl,
    Code::UnterminatedString,
    Code::StringLineBreak,
    Code::InvalidEscape,
    Code::InvalidUnicodeEscape,
    Code::UnterminatedBlockString,
    Code::BlockStringOpening,
    Code::BlockStringClosing,
    Code::BlockStringIndent,
];

const SYMBOLS: [&str; 20] =
    ["..", "??", "<=", ">=", "==", "!=", "(", ")", "{", "}", "<", ">", "=", ",", ":", "|", "?", "*", "+", "-"];

/// The most characters of a number of the rule language, its `_` and `.` counted (§3.2).
const MAX_NUMBER: usize = 1000;

fn syntax<T>(pos: usize, reason: impl Into<String>) -> Result<T, Fail> {
    Err((pos, Code::SchemaSyntax, reason.into()))
}

/// The token at or after `from`, after blanks and comments.
fn lex(text: &str, from: usize) -> Result<Token, Fail> {
    let b = text.as_bytes();
    let i = blanks(text, from)?;
    let spaced = i > from;
    let token = |tok, end| Ok(Token { tok, start: i, end, spaced });
    let Some(&c) = b.get(i) else { return token(Tok::Eof, i) };
    match c {
        b'"' => match string(text, i) {
            Ok((s, end)) => token(Tok::Str(s), end),
            Err(mistake) => token(Tok::BadStr(mistake), i),
        },
        b'0'..=b'9' => {
            let digits = |i: usize| i + b[i..].iter().take_while(|c| c.is_ascii_digit() || **c == b'_').count();
            let whole = digits(i);
            // A point that isn't followed by another one starts a fraction (§3.2).
            let pointed = |at: usize| b.get(at) == Some(&b'.') && b.get(at + 1) != Some(&b'.');
            let end = if pointed(whole) { digits(whole + 1) } else { whole };
            // At most 1000 characters, as a number literal of the core.
            if end - i > MAX_NUMBER {
                let reason = format!("a number of {} characters: at most {MAX_NUMBER}", end - i);
                return Err((i, Code::NumberTooLong, reason));
            }
            // Digits with single `_` between them; before the point `0`, or a digit 1–9 first.
            let grouped =
                |raw: &str| !raw.is_empty() && !raw.starts_with('_') && !raw.ends_with('_') && !raw.contains("__");
            let int = &text[i..whole];
            let fraction = (end > whole).then(|| &text[whole + 1..end]);
            let ok = grouped(int) && (int == "0" || !int.starts_with('0')) && fraction.is_none_or(grouped);
            if !ok || pointed(end) {
                return syntax(i, format!("{} is not a number of the rule language", crate::quote(&text[i..end])));
            }
            if b.get(end).is_some_and(u8::is_ascii_alphabetic) {
                return syntax(i, format!("{} and the word after it are written apart", crate::quote(&text[i..end])));
            }
            token(Tok::Num(int.replace('_', ""), fraction.map(|f| f.replace('_', ""))), end)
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
    Call { name: Name, args: Vec<E> },
    Alt(Vec<P>),
    Seq(Vec<P>),
    Suffix,
    Group,
    Cap { name: Name, body: Option<P>, lo: Option<E> },
}

impl Frame {
    /// Whether the frame is a level of nesting (§7.6).
    fn level(&self) -> bool {
        matches!(
            self,
            Frame::If { .. }
                | Frame::Not
                | Frame::Neg
                | Frame::Paren
                | Frame::Call { .. }
                | Frame::Group
                | Frame::Cap { .. }
        )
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
            Tok::Str(_) | Tok::BadStr(_) => "a string".to_owned(),
            Tok::Num(n, _) => crate::quote(n),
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
            Tok::BadStr(mistake) => Err(mistake.clone()),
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

    /// `decnum`, after the minus of a negative literal if `neg`.
    fn number(&mut self, neg: bool) -> Result<Num, Fail> {
        match &self.cur.tok {
            Tok::Num(digits, fraction) => {
                let n = Num { neg, digits: digits.clone(), fraction: fraction.clone() };
                self.bump()?;
                Ok(n)
            }
            _ => self.fail("a number"),
        }
    }

    /// `literal ::= "-"? decnum | basic_string`: a negative literal is one token (§3.2).
    fn literal(&mut self) -> Result<Lit, Fail> {
        match &self.cur.tok {
            Tok::Str(_) | Tok::BadStr(_) => self.string().map(Lit::Str),
            Tok::Sym("-") => {
                self.bump()?;
                self.glued("a negative literal")?;
                self.number(true).map(Lit::Num)
            }
            _ => self.number(false).map(Lit::Num),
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
            Tok::Str(_) | Tok::BadStr(_) => match self.char_range()? {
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
    fn rule(&mut self) -> Result<Rule, Fail> {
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
        Ok(Rule { by, clauses, examples, pos })
    }

    fn otherwise(&mut self) -> Result<Option<Arc<str>>, Fail> {
        match self.eat_word("otherwise")? {
            true => Ok(Some(self.string()?.into())),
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
                        if stack.len() as u32 > MAX_NESTING {
                            return Err(self.too_deep());
                        }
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
        let start = blanks(self.text, from)?;
        let missing = match self.text.as_bytes().get(from - 1) {
            Some(b',') => "expected an example value after the comma (no comma after an example's last value)",
            _ => "expected an example value",
        };
        let end = value_end(self.text.as_bytes(), start).ok_or((start, Code::SchemaSyntax, missing.to_owned()))?;
        let value = match haus::parse(&self.text[start..end]) {
            Ok(mut values) if values.len() == 1 => values.swap_remove(0),
            Ok(_) => return syntax(start, "expected one example value"),
            Err(e) => {
                let code = if KEPT.contains(&e.code) { e.code } else { Code::SchemaSyntax };
                let what = if code == Code::SchemaSyntax { "is not a haus value" } else { "can't be read" };
                return Err((start + e.offset, code, format!("the example {what}: {}", e.reason)));
            }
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
            if self.depth > MAX_NESTING {
                return Err(self.too_deep());
            }
        }
        self.frames.push(f);
        Ok(())
    }

    fn too_deep(&self) -> Fail {
        (self.pos(), Code::RuleTooLarge, format!("nested more than {MAX_NESTING} levels deep"))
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
            Tok::Sym("-") if matches!(self.peek2()?, Tok::Num(..)) => {
                self.bump()?;
                let n = self.number(true)?;
                self.expr(Expr::Num(n))
            }
            Tok::Sym("-") => {
                self.bump()?;
                self.push(Frame::Neg)?;
                Step::Start(Want::Unary)
            }
            Tok::Num(..) => {
                let n = self.number(false)?;
                self.expr(Expr::Num(n))
            }
            Tok::Str(s) => {
                self.bump()?;
                self.expr(Expr::Str(s))
            }
            Tok::BadStr(mistake) => return Err(mistake),
            Tok::Sym("(") => {
                self.bump()?;
                self.push(Frame::Paren)?;
                Step::Start(Want::Expr)
            }
            Tok::Low(w) if (w == "len" || w == "has") && *self.peek2()? == Tok::Sym("(") => {
                self.bump()?;
                self.bump()?;
                self.call(Name { text: w, pos })?
            }
            Tok::Low(_) => {
                let name = self.name()?;
                if self.eat_sym("(")? {
                    self.call(name)?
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
    fn call(&mut self, name: Name) -> Result<Step, Fail> {
        if self.depth >= MAX_NESTING {
            return Err(self.too_deep());
        }
        if self.eat_sym(")")? {
            return Ok(self.expr(Expr::Call(name, vec![])));
        }
        self.push(Frame::Call { name, args: vec![] })?;
        Ok(Step::Start(Want::Expr))
    }

    /// Whether the next token can start a part of a pattern (§3.3): a string, `(`, `{`, or a `pname`.
    fn starts_part(&self) -> bool {
        match &self.cur.tok {
            Tok::Str(_) | Tok::BadStr(_) | Tok::Sym("(") | Tok::Sym("{") => true,
            Tok::Low(w) => w != "_" && w != "import" && !WORDS.contains(&w.as_str()),
            _ => false,
        }
    }

    fn prim(&mut self) -> Result<Step, Fail> {
        let pos = self.pos();
        Ok(match self.cur.tok.clone() {
            Tok::Str(_) | Tok::BadStr(_) => match self.char_range()? {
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

    /// A count of a repetition: the digits of an integer right after `*` or `..`, of any length.
    fn count(&mut self) -> Result<String, Fail> {
        self.glued("a repetition")?;
        match self.number(false)? {
            Num { digits, fraction: None, .. } => Ok(digits),
            _ => syntax(self.pos(), "a count has no fraction"),
        }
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
            Frame::Call { name, mut args } => {
                args.push(v);
                if self.eat_sym(",")? {
                    self.push(Frame::Call { name, args })?;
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
                    true if !self.cur.spaced => {
                        return syntax(self.pos(), "a blank stands between two parts of a pattern: \"a\" \"b\"");
                    }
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
                if !matches!(self.cur.tok, Tok::Num(..)) {
                    return Ok(self.pat(Pat::Star(v)));
                }
                let value = |digits: &str| digits.parse::<u64>().unwrap_or(u64::MAX);
                let n = self.count()?;
                let least = value(&n);
                if !self.is_sym("..") {
                    return Ok(self.pat(Pat::Rep { body: v, least, most: Some(least), reversed: false }));
                }
                self.glued("a repetition")?;
                self.bump()?;
                if !matches!(self.cur.tok, Tok::Num(..)) {
                    return Ok(self.pat(Pat::Rep { body: v, least, most: None, reversed: false }));
                }
                let m = self.count()?;
                let reversed = (m.len(), &m) < (n.len(), &n);
                self.pat(Pat::Rep { body: v, least, most: Some(value(&m)), reversed })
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
    let reason =
        format!("{} names a definition, so it can't name a capture, parameter or binder", crate::quote(&clash.text));
    Some((clash.pos, Code::SchemaSyntax, reason))
}
