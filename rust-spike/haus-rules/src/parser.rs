//! The parser: recursive descent over the draft's grammar.

use crate::ast::*;
use crate::lexer::{Tok, Token, lex};
use crate::{Code, Error};

/// The words of the language and the class names: never a name (draft, "Patterns").
pub const RESERVED: [&str; 26] = [
    "type",
    "fn",
    "pattern",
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
    "digit",
    "upper",
    "lower",
    "alpha",
    "alnum",
];

/// Words that end a condition list: the start of the next clause, example or definition.
const STOPS: [&str; 6] = ["where", "ok", "bad", "type", "fn", "pattern"];

pub const MAX_NESTING: u32 = 128;

pub fn parse(src: &str) -> Result<Vec<Item>, Error> {
    let mut p = Parser { toks: lex(src)?, i: 0, depth: 0 };
    let mut items = Vec::new();
    while p.peek() != &Tok::Eof {
        items.push(p.item()?);
    }
    Ok(items)
}

struct Parser {
    toks: Vec<Token>,
    i: usize,
    depth: u32,
}

impl Parser {
    fn peek(&self) -> &Tok {
        &self.toks[self.i].tok
    }

    fn peek2(&self) -> &Tok {
        &self.toks[(self.i + 1).min(self.toks.len() - 1)].tok
    }

    fn line(&self) -> Line {
        self.toks[self.i].line
    }

    fn bump(&mut self) -> Tok {
        let t = self.toks[self.i].tok.clone();
        self.i = (self.i + 1).min(self.toks.len() - 1);
        t
    }

    fn fail<T>(&self, what: &str) -> Result<T, Error> {
        Err(Error::new(Code::Syntax, self.line(), &format!("expected {what}, found {:?}", self.peek())))
    }

    fn is_sym(&self, s: &str) -> bool {
        matches!(self.peek(), Tok::Sym(x) if *x == s)
    }

    fn is_word(&self, w: &str) -> bool {
        matches!(self.peek(), Tok::Low(x) if x == w)
    }

    fn eat_sym(&mut self, s: &str) -> bool {
        self.is_sym(s) && {
            self.bump();
            true
        }
    }

    fn eat_word(&mut self, w: &str) -> bool {
        self.is_word(w) && {
            self.bump();
            true
        }
    }

    fn sym(&mut self, s: &str) -> Result<(), Error> {
        if self.eat_sym(s) { Ok(()) } else { self.fail(&format!("`{s}`")) }
    }

    fn word(&mut self, w: &str) -> Result<(), Error> {
        if self.eat_word(w) { Ok(()) } else { self.fail(&format!("`{w}`")) }
    }

    fn at_stop(&self) -> bool {
        self.peek() == &Tok::Eof || STOPS.iter().any(|w| self.is_word(w))
    }

    /// A name a definition, parameter, capture or binder may use.
    fn name(&mut self) -> Result<String, Error> {
        match self.peek().clone() {
            Tok::Low(w) if w == "_" || RESERVED.contains(&w.as_str()) => {
                Err(Error::new(Code::Syntax, self.line(), &format!("`{w}` is reserved, not a name")))
            }
            Tok::Low(w) => {
                self.bump();
                Ok(w)
            }
            _ => self.fail("a name"),
        }
    }

    fn up(&mut self) -> Result<String, Error> {
        match self.bump() {
            Tok::Up(w) => Ok(w),
            _ => {
                self.i -= 1;
                self.fail("a type name or tag")
            }
        }
    }

    fn string(&mut self) -> Result<String, Error> {
        match self.bump() {
            Tok::Str(s) => Ok(s),
            _ => {
                self.i -= 1;
                self.fail("a string")
            }
        }
    }

    fn nat(&mut self) -> Result<u64, Error> {
        match self.bump() {
            Tok::Num(n) => Ok(n),
            _ => {
                self.i -= 1;
                self.fail("a number")
            }
        }
    }

    fn num(&mut self) -> Result<i64, Error> {
        let line = self.line();
        i64::try_from(self.nat()?).map_err(|_| Error::new(Code::Syntax, line, "number too large"))
    }

    /// Runs `f` one nesting level deeper (draft limit: 128).
    fn nested<T>(&mut self, f: impl FnOnce(&mut Self) -> Result<T, Error>) -> Result<T, Error> {
        self.depth += 1;
        if self.depth > MAX_NESTING {
            return Err(Error::new(Code::TooLarge, self.line(), "nested more than 128 levels deep"));
        }
        let r = f(self);
        self.depth -= 1;
        r
    }

    // ── definitions ─────────────────────────────────────────────

    fn item(&mut self) -> Result<Item, Error> {
        let line = self.line();
        if self.eat_word("fn") {
            let name = self.name()?;
            self.sym("(")?;
            let params = self.list(")", Self::name)?;
            self.sym("=")?;
            let body = self.expr()?;
            Ok(Item::Fn(FnDef { name, params, body, line }))
        } else if self.eat_word("pattern") {
            let name = self.name()?;
            self.sym("=")?;
            let body = self.pattern()?;
            let conds = if self.eat_word("where") { self.conds()? } else { Vec::new() };
            Ok(Item::Pattern(PatDef { name, body, conds, line }))
        } else if self.eat_word("type") {
            self.typedef(line).map(Item::Type)
        } else {
            self.fail("`fn`, `pattern` or `type`")
        }
    }

    /// `a, b, …` up to `close` (consumed); empty allowed.
    fn list<T>(&mut self, close: &str, mut f: impl FnMut(&mut Self) -> Result<T, Error>) -> Result<Vec<T>, Error> {
        let mut out = Vec::new();
        while !self.eat_sym(close) {
            if !out.is_empty() {
                self.sym(",")?;
            }
            out.push(f(self)?);
        }
        Ok(out)
    }

    fn typedef(&mut self, line: Line) -> Result<TypeDef, Error> {
        let name = self.up()?;
        let mut params = Vec::new();
        while let Tok::Low(_) = self.peek() {
            params.push(self.name()?);
        }
        self.sym("=")?;
        let shape = self.shape()?;
        let by = if self.eat_word("by") { Some(self.string()?) } else { None };
        let mut clauses = Vec::new();
        while self.is_word("where") {
            clauses.push(self.clause()?);
        }
        let mut examples = Vec::new();
        while self.is_word("ok") || self.is_word("bad") {
            let line = self.line();
            let ok = self.bump() == Tok::Low("ok".into());
            examples.push(Example { ok, value: self.value()?, line });
        }
        Ok(TypeDef { name, params, shape, by, clauses, examples, line })
    }

    /// A variant `[closed] < … >`, or any other type read loosely up to the rule.
    fn shape(&mut self) -> Result<Shape, Error> {
        let closed = self.is_word("closed") && self.peek2() == &Tok::Sym("<");
        if closed {
            self.bump();
        }
        if !self.eat_sym("<") {
            while !self.at_stop() && !self.is_word("by") {
                self.bump();
            }
            return Ok(Shape::Other);
        }
        let mut alts = Vec::new();
        loop {
            if self.eat_word("tag") {
                alts.push(Alt::TagPattern(self.pattern()?));
            } else if !self.is_sym(">") {
                let tag = self.up()?;
                let mut args = Vec::new();
                while !self.is_sym("|") && !self.is_sym(">") {
                    args.push(match self.bump() {
                        Tok::Up(t) => t,
                        Tok::Eof => return self.fail("`>`"),
                        _ => "?".to_string(), // a parameter or a compound type: only skipped
                    });
                }
                alts.push(Alt::Case { tag, args });
            }
            if !self.eat_sym("|") {
                break;
            }
        }
        self.sym(">")?;
        Ok(Shape::Variant(alts))
    }

    fn clause(&mut self) -> Result<Clause, Error> {
        let line = self.line();
        self.word("where")?;
        let binder = self.binder()?;
        self.sym(":")?;
        Ok(Clause { binder, conds: self.conds()?, line })
    }

    fn binder(&mut self) -> Result<Binder, Error> {
        let tag = self.up()?;
        let subs = if self.eat_sym("(") { self.list(")", Self::sub)? } else { Vec::new() };
        Ok(Binder { tag, subs })
    }

    fn sub(&mut self) -> Result<Sub, Error> {
        if self.is_word("_") {
            self.bump();
            Ok(Sub::Skip)
        } else if let Tok::Up(_) = self.peek() {
            self.binder().map(Sub::Binder)
        } else {
            self.name().map(Sub::Name)
        }
    }

    /// `cond, cond, …` with an optional trailing comma.
    fn conds(&mut self) -> Result<Vec<Cond>, Error> {
        let mut out = vec![self.cond()?];
        while self.eat_sym(",") && !self.at_stop() {
            out.push(self.cond()?);
        }
        Ok(out)
    }

    fn cond(&mut self) -> Result<Cond, Error> {
        let line = self.line();
        let is = matches!(self.peek(), Tok::Low(_)) && self.peek2() == &Tok::Low("is".into());
        let test = if is {
            let name = self.name()?;
            self.bump();
            Test::Is(name, self.pattern()?)
        } else {
            Test::Expr(self.expr()?)
        };
        let otherwise = if self.eat_word("otherwise") { Some(self.string()?) } else { None };
        Ok(Cond { test, otherwise, line })
    }

    fn value(&mut self) -> Result<Value, Error> {
        match self.peek().clone() {
            Tok::Up(_) => {
                let tag = self.up()?;
                let args = if self.eat_sym("(") { self.list(")", Self::value)? } else { Vec::new() };
                Ok(Value::Tag(tag, args))
            }
            Tok::Str(_) => self.string().map(Value::Str),
            Tok::Sym("-") => {
                self.bump();
                Ok(Value::Num(-self.num()?))
            }
            _ => self.num().map(Value::Num),
        }
    }

    // ── patterns ────────────────────────────────────────────────

    fn pattern(&mut self) -> Result<Pat, Error> {
        self.nested(|p| {
            let mut alts = vec![p.pseq()?];
            while p.eat_sym("|") {
                alts.push(p.pseq()?);
            }
            Ok(if alts.len() == 1 { alts.pop().unwrap() } else { Pat::Alt(alts) })
        })
    }

    fn starts_pprim(&self) -> bool {
        match self.peek() {
            Tok::Str(_) | Tok::Sym("(") | Tok::Sym("{") => true,
            Tok::Low(w) => !RESERVED.contains(&w.as_str()) || class(w).is_some(),
            _ => false,
        }
    }

    fn pseq(&mut self) -> Result<Pat, Error> {
        let mut seq = vec![self.prep()?];
        while self.starts_pprim() {
            seq.push(self.prep()?);
        }
        Ok(if seq.len() == 1 { seq.pop().unwrap() } else { Pat::Seq(seq) })
    }

    fn prep(&mut self) -> Result<Pat, Error> {
        let p = self.pprim()?;
        if self.eat_sym("?") {
            return Ok(Pat::Opt(Box::new(p)));
        }
        if !self.eat_sym("*") {
            return Ok(p);
        }
        let Tok::Num(_) = self.peek() else { return Ok(Pat::Rep(Box::new(p), 0, None)) };
        let line = self.line();
        let count = |n: u64| u32::try_from(n).map_err(|_| Error::new(Code::TooLarge, line, "count too large"));
        let n = count(self.nat()?)?;
        if !self.eat_sym("..") {
            return Ok(Pat::Rep(Box::new(p), n, Some(n)));
        }
        let m = if let Tok::Num(_) = self.peek() { Some(count(self.nat()?)?) } else { None };
        Ok(Pat::Rep(Box::new(p), n, m))
    }

    fn pprim(&mut self) -> Result<Pat, Error> {
        match self.peek().clone() {
            Tok::Str(s) => {
                self.bump();
                if !self.eat_sym("..") {
                    return Ok(Pat::Lit(s.chars().collect()));
                }
                let line = self.line();
                let hi = self.string()?;
                match (one_char(&s), one_char(&hi)) {
                    (Some(a), Some(b)) => Ok(Pat::Range(a, b)),
                    _ => Err(Error::new(Code::Invalid, line, "a range's ends are single characters")),
                }
            }
            Tok::Low(w) if class(&w).is_some() => {
                self.bump();
                Ok(Pat::Class(class(&w).unwrap()))
            }
            Tok::Low(_) => self.name().map(Pat::Ref),
            Tok::Sym("(") => {
                self.bump();
                let p = self.pattern()?;
                self.sym(")")?;
                Ok(p)
            }
            Tok::Sym("{") => {
                self.bump();
                self.nested(|p| {
                    let name = p.name()?;
                    p.sym(":")?;
                    let body = p.pattern()?;
                    let range = if p.eat_word("in") {
                        let lo = p.sum()?;
                        p.sym("..")?;
                        Some((lo, p.sum()?))
                    } else {
                        None
                    };
                    p.sym("}")?;
                    Ok(Pat::Cap(Box::new(Capture { name, body, range })))
                })
            }
            _ => self.fail("a pattern"),
        }
    }

    // ── expressions ─────────────────────────────────────────────

    fn expr(&mut self) -> Result<Expr, Error> {
        self.nested(|p| {
            if !p.eat_word("if") {
                return p.disj();
            }
            let c = p.expr()?;
            p.word("then")?;
            let a = p.expr()?;
            p.word("else")?;
            Ok(Expr::If(Box::new(c), Box::new(a), Box::new(p.expr()?)))
        })
    }

    fn disj(&mut self) -> Result<Expr, Error> {
        let mut e = self.conj()?;
        while self.eat_word("or") {
            e = Expr::Or(Box::new(e), Box::new(self.conj()?));
        }
        Ok(e)
    }

    fn conj(&mut self) -> Result<Expr, Error> {
        let mut e = self.neg()?;
        while self.eat_word("and") {
            e = Expr::And(Box::new(e), Box::new(self.neg()?));
        }
        Ok(e)
    }

    fn neg(&mut self) -> Result<Expr, Error> {
        if self.eat_word("not") { self.nested(|p| Ok(Expr::Not(Box::new(p.neg()?)))) } else { self.cmp() }
    }

    fn cmp(&mut self) -> Result<Expr, Error> {
        let a = self.sum()?;
        let op = match self.peek() {
            Tok::Sym("==") => CmpOp::Eq,
            Tok::Sym("!=") => CmpOp::Ne,
            Tok::Sym("<") => CmpOp::Lt,
            Tok::Sym("<=") => CmpOp::Le,
            Tok::Sym(">") => CmpOp::Gt,
            Tok::Sym(">=") => CmpOp::Ge,
            Tok::Low(w) if w == "in" => {
                self.bump();
                if self.eat_sym("{") {
                    let lits = self.list("}", Self::lit)?;
                    return Ok(Expr::InSet(Box::new(a), lits));
                }
                let lo = self.sum()?;
                self.sym("..")?;
                return Ok(Expr::InRange(Box::new(a), Box::new(lo), Box::new(self.sum()?)));
            }
            _ => return Ok(a),
        };
        self.bump();
        Ok(Expr::Cmp(op, Box::new(a), Box::new(self.sum()?)))
    }

    fn lit(&mut self) -> Result<Lit, Error> {
        match self.peek() {
            Tok::Str(_) => self.string().map(Lit::Str),
            Tok::Sym("-") => {
                self.bump();
                Ok(Lit::Num(-self.num()?))
            }
            _ => self.num().map(Lit::Num),
        }
    }

    fn sum(&mut self) -> Result<Expr, Error> {
        let mut e = self.term()?;
        loop {
            let op = if self.eat_sym("+") {
                BinOp::Add
            } else if self.eat_sym("-") {
                BinOp::Sub
            } else {
                return Ok(e);
            };
            e = Expr::Bin(op, Box::new(e), Box::new(self.term()?));
        }
    }

    fn term(&mut self) -> Result<Expr, Error> {
        let mut e = self.unary()?;
        loop {
            let op = if self.eat_sym("*") {
                BinOp::Mul
            } else if self.eat_word("div") {
                BinOp::Div
            } else if self.eat_word("mod") {
                BinOp::Mod
            } else {
                return Ok(e);
            };
            e = Expr::Bin(op, Box::new(e), Box::new(self.unary()?));
        }
    }

    fn unary(&mut self) -> Result<Expr, Error> {
        match self.peek().clone() {
            Tok::Sym("-") => {
                self.bump();
                self.nested(|p| Ok(Expr::Neg(Box::new(p.unary()?))))
            }
            Tok::Num(_) => self.num().map(Expr::Num),
            Tok::Str(s) => {
                self.bump();
                Ok(Expr::Str(s))
            }
            Tok::Sym("(") => {
                self.bump();
                let e = self.expr()?;
                self.sym(")")?;
                Ok(e)
            }
            Tok::Low(w) if w == "has" => {
                self.bump();
                self.sym("(")?;
                let n = self.name()?;
                self.sym(")")?;
                Ok(Expr::Has(n))
            }
            Tok::Low(w) if w == "len" => {
                self.bump();
                self.sym("(")?;
                let e = self.expr()?;
                self.sym(")")?;
                Ok(Expr::Len(Box::new(e)))
            }
            Tok::Low(_) => {
                let n = self.name()?;
                if self.eat_sym("(") {
                    let args = self.list(")", Self::expr)?;
                    Ok(Expr::Call(n, args))
                } else if self.eat_sym("??") {
                    let line = self.line();
                    match self.lit()? {
                        Lit::Num(d) if d < 0 => Err(Error::new(Code::Syntax, line, "a default is a literal")),
                        d => Ok(Expr::Default(n, d)),
                    }
                } else {
                    Ok(Expr::Var(n))
                }
            }
            _ => self.fail("an expression"),
        }
    }
}

fn class(w: &str) -> Option<ClassName> {
    match w {
        "digit" => Some(ClassName::Digit),
        "upper" => Some(ClassName::Upper),
        "lower" => Some(ClassName::Lower),
        "alpha" => Some(ClassName::Alpha),
        "alnum" => Some(ClassName::Alnum),
        _ => None,
    }
}

fn one_char(s: &str) -> Option<char> {
    let mut cs = s.chars();
    cs.next().filter(|_| cs.next().is_none())
}
