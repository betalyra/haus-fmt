//! The parser: recursive descent over the draft's grammar (draft 3).

use crate::ast::*;
use crate::lexer::{Tok, Token, lex};
use crate::{Code, Error};

/// The words of the language and the class names: never a name (draft, "Patterns").
pub const RESERVED: [&str; 27] = [
    "type",
    "fn",
    "pattern",
    "class",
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
const STOPS: [&str; 7] = ["where", "ok", "bad", "type", "fn", "pattern", "class"];

/// Nesting of patterns and expressions: groups, captures, parentheses, call
/// arguments, `not`, unary `-` and `if` each count one level.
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

    /// Whether a blank or comment stands before the next token.
    fn spaced(&self) -> bool {
        self.toks[self.i].spaced
    }

    fn bump(&mut self) -> Tok {
        let t = self.toks[self.i].tok.clone();
        self.i = (self.i + 1).min(self.toks.len() - 1);
        t
    }

    fn err<T>(&self, code: Code, m: &str) -> Result<T, Error> {
        Err(Error::new(code, self.line(), m))
    }

    fn fail<T>(&self, what: &str) -> Result<T, Error> {
        self.err(Code::Syntax, &format!("expected {what}, found {:?}", self.peek()))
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

    /// The next token, which must follow the previous one without a blank.
    fn glued(&self, what: &str) -> Result<(), Error> {
        if self.spaced() { self.err(Code::Syntax, &format!("no blank is allowed inside {what}")) } else { Ok(()) }
    }

    fn at_stop(&self) -> bool {
        self.peek() == &Tok::Eof || STOPS.iter().any(|w| self.is_word(w))
    }

    /// A name a definition, parameter, capture or binder may use.
    fn name(&mut self) -> Result<String, Error> {
        match self.peek().clone() {
            Tok::Low(w) if w == "_" || RESERVED.contains(&w.as_str()) => {
                self.err(Code::Syntax, &format!("`{w}` is reserved, not a name"))
            }
            Tok::Low(w) => {
                self.bump();
                Ok(w)
            }
            _ => self.fail("a name"),
        }
    }

    fn up(&mut self) -> Result<String, Error> {
        match self.peek().clone() {
            Tok::Up(w) => {
                self.bump();
                Ok(w)
            }
            _ => self.fail("a type name or tag"),
        }
    }

    fn string(&mut self) -> Result<String, Error> {
        match self.peek().clone() {
            Tok::Str(s) => {
                self.bump();
                Ok(s)
            }
            _ => self.fail("a string"),
        }
    }

    fn nat(&mut self) -> Result<u64, Error> {
        match self.peek() {
            Tok::Num(n) => {
                let n = *n;
                self.bump();
                Ok(n)
            }
            _ => self.fail("a number"),
        }
    }

    fn num(&mut self) -> Result<i64, Error> {
        let line = self.line();
        i64::try_from(self.nat()?).map_err(|_| Error::new(Code::Syntax, line, "number too large"))
    }

    /// A number literal, possibly negated.
    fn signed(&mut self) -> Result<i64, Error> {
        if self.eat_sym("-") { Ok(-self.num()?) } else { self.num() }
    }

    /// Runs `f` one nesting level deeper.
    fn nested<T>(&mut self, f: impl FnOnce(&mut Self) -> Result<T, Error>) -> Result<T, Error> {
        self.depth += 1;
        if self.depth > MAX_NESTING {
            return self.err(Code::TooLarge, &format!("nested more than {MAX_NESTING} levels deep"));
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
        } else if self.eat_word("class") {
            let name = self.name()?;
            self.sym("=")?;
            let mut items = vec![self.class_item()?];
            while self.eat_sym("|") {
                items.push(self.class_item()?);
            }
            Ok(Item::Class(ClassDef { name, items, line }))
        } else if self.eat_word("type") {
            self.typedef(line).map(Item::Type)
        } else {
            self.fail("`fn`, `pattern`, `class` or `type`")
        }
    }

    fn class_item(&mut self) -> Result<ClassItem, Error> {
        match self.peek().clone() {
            Tok::Str(_) => {
                let (lo, hi) = self.char_range()?;
                Ok(hi.map_or(ClassItem::Char(lo.clone()), |hi| ClassItem::Range(lo, hi)))
            }
            Tok::Low(w) => {
                self.bump();
                Ok(ClassItem::Class(w))
            }
            _ => self.fail("a character, a range or a class"),
        }
    }

    /// `"a"` or `"a".."f"`, without blanks inside the range.
    fn char_range(&mut self) -> Result<(String, Option<String>), Error> {
        let lo = self.string()?;
        if !self.is_sym("..") {
            return Ok((lo, None));
        }
        self.glued("a range")?;
        self.bump();
        self.glued("a range")?;
        Ok((lo, Some(self.string()?)))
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
        let mut t = TypeDef {
            name,
            params,
            shape,
            by: None,
            clauses: Vec::new(),
            tag_clause: None,
            examples: Vec::new(),
            line,
        };
        // rule ::= "by" basic_string clause* example+
        if !self.eat_word("by") {
            return match self.peek() {
                Tok::Low(w) if ["where", "ok", "bad"].contains(&w.as_str()) => self.fail("`by` before a rule"),
                _ => Ok(t),
            };
        }
        t.by = Some(self.string()?);
        while self.is_word("where") {
            if self.peek2() == &Tok::Low("tag".into()) {
                t.tag_clause = Some(self.tag_clause()?);
            } else {
                t.clauses.push(self.clause()?);
            }
        }
        while self.is_word("ok") || self.is_word("bad") {
            let line = self.line();
            let ok = self.bump() == Tok::Low("ok".into());
            t.examples.push(Example { ok, value: self.value()?, line });
        }
        if t.examples.is_empty() {
            return self.fail("an `ok` or `bad` example");
        }
        Ok(t)
    }

    /// A variant `[closed] < … >`, or any other type read loosely up to the rule.
    fn shape(&mut self) -> Result<Shape, Error> {
        if self.is_word("closed") && self.peek2() == &Tok::Sym("<") {
            self.bump();
        }
        if !self.eat_sym("<") {
            while !self.at_stop() && !self.is_word("by") {
                self.bump();
            }
            return Ok(Shape::Other);
        }
        let mut cases = Vec::new();
        while !self.eat_sym(">") {
            if !cases.is_empty() {
                self.sym("|")?;
            }
            let tag = self.up()?;
            let mut args = Vec::new();
            while !self.is_sym("|") && !self.is_sym(">") {
                args.push(match self.bump() {
                    Tok::Up(t) => t,
                    Tok::Eof => return self.fail("`>`"),
                    _ => "?".to_string(), // a parameter or a compound type: only skipped
                });
            }
            cases.push(Case { tag, args });
        }
        Ok(Shape::Variant(cases))
    }

    fn clause(&mut self) -> Result<Clause, Error> {
        let line = self.line();
        self.word("where")?;
        let binder = self.binder()?;
        self.sym(":")?;
        Ok(Clause { binder, conds: self.conds()?, line })
    }

    fn tag_clause(&mut self) -> Result<Cond, Error> {
        let line = self.line();
        self.word("where")?;
        self.word("tag")?;
        self.word("is")?;
        let test = Test::Is("tag".into(), self.pattern()?);
        let otherwise = if self.eat_word("otherwise") { Some(self.string()?) } else { None };
        Ok(Cond { test, otherwise, line })
    }

    fn binder(&mut self) -> Result<Binder, Error> {
        let tag = self.up()?;
        let subs = if self.eat_sym("(") { self.list(")", Self::sub)? } else { Vec::new() };
        Ok(Binder { tag, subs })
    }

    fn sub(&mut self) -> Result<Sub, Error> {
        if self.eat_word("_") {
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
            _ => self.signed().map(Value::Num),
        }
    }

    // ── patterns ────────────────────────────────────────────────

    fn pattern(&mut self) -> Result<Pat, Error> {
        let mut alts = vec![self.pseq()?];
        while self.eat_sym("|") {
            alts.push(self.pseq()?);
        }
        Ok(if alts.len() == 1 { alts.pop().unwrap() } else { Pat::Alt(alts) })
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

    /// `p`, `p?`, `p*`, `p*n`, `p*n..m`, `p*n..`: no blank inside the suffix.
    fn prep(&mut self) -> Result<Pat, Error> {
        let p = self.pprim()?;
        if !self.is_sym("?") && !self.is_sym("*") {
            return Ok(p);
        }
        self.glued("a repetition")?;
        if self.eat_sym("?") {
            return Ok(Pat::Opt(Box::new(p)));
        }
        self.bump();
        let Tok::Num(_) = self.peek() else { return Ok(Pat::Rep(Box::new(p), 0, None)) };
        self.glued("a repetition")?;
        let line = self.line();
        let count = |n: u64| u32::try_from(n).map_err(|_| Error::new(Code::TooLarge, line, "count too large"));
        let n = count(self.nat()?)?;
        if !self.is_sym("..") {
            return Ok(Pat::Rep(Box::new(p), n, Some(n)));
        }
        self.glued("a repetition")?;
        self.bump();
        let Tok::Num(_) = self.peek() else { return Ok(Pat::Rep(Box::new(p), n, None)) };
        self.glued("a repetition")?;
        let m = count(self.nat()?)?;
        Ok(Pat::Rep(Box::new(p), n, Some(m)))
    }

    fn pprim(&mut self) -> Result<Pat, Error> {
        match self.peek().clone() {
            Tok::Str(_) => match self.char_range()? {
                (lo, None) => Ok(Pat::Lit(lo.chars().collect())),
                (lo, Some(hi)) => Ok(Pat::Range(lo, hi)),
            },
            Tok::Low(w) if class(&w).is_some() => {
                self.bump();
                Ok(Pat::Class(class(&w).unwrap()))
            }
            Tok::Low(_) => self.name().map(Pat::Ref),
            Tok::Sym("(") => {
                self.bump();
                let p = self.nested(Self::pattern)?;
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
        if !self.eat_word("if") {
            return self.disj();
        }
        self.nested(|p| {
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
            _ => self.signed().map(Lit::Num),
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
                let e = self.nested(Self::expr)?;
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
                let e = self.nested(Self::expr)?;
                self.sym(")")?;
                Ok(Expr::Len(Box::new(e)))
            }
            Tok::Low(_) => {
                let n = self.name()?;
                if self.eat_sym("(") {
                    let args = self.nested(|p| p.list(")", Self::expr))?;
                    Ok(Expr::Call(n, args))
                } else if self.eat_sym("??") {
                    Ok(Expr::Default(n, self.lit()?))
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
