//! The parser: recursive descent over the draft's grammar (draft 3).

use crate::ast::*;
use crate::lexer::{Tok, Token, lex};
use crate::{Code, Error};

/// The words of the language, `import` and the built-in character sets: never a name (§3.1).
pub const RESERVED: [&str; 28] = [
    "import",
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
    "digit",
    "upper",
    "lower",
    "alpha",
    "alnum",
];

/// Words that end a condition list: the start of the next clause, example or definition
/// (an attribute's `@`, too, below).
const STOPS: [&str; 8] = ["where", "ok", "bad", "type", "fn", "pattern", "chars", "import"];

/// Nesting of patterns and expressions: groups, captures, parentheses, call
/// arguments, `not`, unary `-` and `if` each count one level. Over 128 is an
/// error of step 4 (the compiler reports it); the parser only records it.
pub const MAX_NESTING: u32 = 128;

/// Deeper than this the parser stops at once (`rule-too-large`), to keep its
/// recursion bounded: not in the draft, see the report.
const PARSER_DEPTH_CAP: u32 = 2000;

pub fn parse(src: &str) -> Result<Vec<Item>, Error> {
    let mut p = Parser { toks: lex(src)?, i: 0, depth: 0, max_depth: 0, refs: Vec::new() };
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
    /// The deepest nesting in the current definition.
    max_depth: u32,
    /// The current definition's references to named patterns and character sets, with their depth.
    refs: Vec<(String, u32)>,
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
        self.peek() == &Tok::Eof || self.is_sym("@") || STOPS.iter().any(|w| self.is_word(w))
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
        self.max_depth = self.max_depth.max(self.depth);
        if self.depth > PARSER_DEPTH_CAP {
            return self.err(Code::TooLarge, &format!("nested more than {PARSER_DEPTH_CAP} levels deep"));
        }
        let r = f(self);
        self.depth -= 1;
        r
    }

    // ── definitions ─────────────────────────────────────────────

    fn item(&mut self) -> Result<Item, Error> {
        let line = self.line();
        self.max_depth = 0;
        self.refs.clear();
        if self.eat_word("import") {
            let Tok::Module(module) = self.peek().clone() else { return self.fail("a module") };
            self.bump();
            self.sym("(")?;
            let mut names = vec![self.up()?];
            while self.eat_sym(",") && !self.is_sym(")") {
                names.push(self.up()?);
            }
            self.sym(")")?;
            Ok(Item::Import(Import { module, names, line }))
        } else if self.eat_word("fn") {
            let name = self.name()?;
            self.sym("(")?;
            let params = self.list(")", Self::name)?;
            self.sym("=")?;
            let body = self.expr()?;
            Ok(Item::Fn(FnDef { name, params, body, line, depth: self.max_depth }))
        } else if self.eat_word("pattern") {
            let name = self.name()?;
            self.sym("=")?;
            let body = self.pattern()?;
            let conds = if self.eat_word("where") { self.conds()? } else { Vec::new() };
            Ok(Item::Pattern(PatDef {
                name,
                body,
                conds,
                line,
                depth: self.max_depth,
                refs: std::mem::take(&mut self.refs),
            }))
        } else if self.eat_word("chars") {
            let name = self.name()?;
            self.sym("=")?;
            let mut items = vec![self.class_item()?];
            while self.eat_sym("|") {
                items.push(self.class_item()?);
            }
            Ok(Item::Class(ClassDef { name, items, line }))
        } else {
            self.attributes()?;
            let line = self.line();
            if self.eat_word("type") {
                self.typedef(line).map(Item::Type)
            } else {
                self.fail("`import`, `fn`, `pattern`, `chars` or `type`")
            }
        }
    }

    fn class_item(&mut self) -> Result<ClassItem, Error> {
        match self.peek().clone() {
            Tok::Str(_) => {
                let (lo, hi) = self.char_range()?;
                Ok(hi.map_or(ClassItem::Char(lo.clone()), |hi| ClassItem::Range(lo, hi)))
            }
            // A `pname`: a built-in character set, or a name.
            Tok::Low(w) if class(&w).is_some() => {
                self.bump();
                Ok(ClassItem::Class(w))
            }
            Tok::Low(_) => self.name().map(ClassItem::Class),
            _ => self.fail("a character, a range or a character set"),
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
            tag_clauses: Vec::new(),
            examples: Vec::new(),
            line,
            depth: 0,
            refs: Vec::new(),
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
                t.tag_clauses.push(self.tag_clause()?);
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
        t.depth = self.max_depth;
        t.refs = std::mem::take(&mut self.refs);
        Ok(t)
    }

    /// The type of a definition (spec/grammar.ebnf, `type`): a variant alone is
    /// a possible rule type; anything else is only parsed.
    fn shape(&mut self) -> Result<Shape, Error> {
        let start = self.i;
        if let Tok::Up(_) = self.peek()
            && self.starts_atom_at(self.i + 1)
        {
            self.bump();
            while self.starts_atom_at(self.i) {
                self.atom()?;
            }
            return Ok(Shape::Other);
        }
        let atom = self.atom()?;
        Ok(if self.i > start { atom } else { Shape::Other })
    }

    /// Whether the token at `k` can start an atom of a type.
    fn starts_atom_at(&self, k: usize) -> bool {
        match &self.toks[k.min(self.toks.len() - 1)].tok {
            Tok::Up(_) | Tok::Sym("(") | Tok::Sym("{") | Tok::Sym("<") => true,
            Tok::Low(w) => {
                w == "closed"
                    || !["type", "import", "by", "where", "ok", "bad", "fn", "pattern", "chars"].contains(&w.as_str())
            }
            _ => false,
        }
    }

    fn atom(&mut self) -> Result<Shape, Error> {
        match self.peek().clone() {
            Tok::Up(_) => {
                self.bump();
                Ok(Shape::Other)
            }
            Tok::Low(w) if w == "closed" => {
                self.bump();
                match self.peek() {
                    Tok::Sym("{") => self.record_type(),
                    Tok::Sym("<") => self.variant_type(false),
                    _ => self.fail("`{` or `<` after `closed`"),
                }
            }
            Tok::Low(w) if w != "type" && w != "import" => {
                self.bump(); // a parameter
                Ok(Shape::Other)
            }
            Tok::Sym("(") => {
                self.bump();
                self.shape()?;
                self.sym(")")?;
                Ok(Shape::Other)
            }
            Tok::Sym("{") => self.record_type(),
            Tok::Sym("<") => self.variant_type(true),
            _ => self.fail("a type"),
        }
    }

    fn record_type(&mut self) -> Result<Shape, Error> {
        self.sym("{")?;
        while !self.eat_sym("}") {
            self.attributes()?;
            if !self.spread()? {
                match self.bump() {
                    Tok::Low(_) | Tok::Str(_) => {}
                    _ => {
                        self.i -= 1;
                        return self.fail("a field");
                    }
                }
                self.eat_sym("?");
                self.sym(":")?;
                self.shape()?;
            }
            if !self.eat_sym(",") {
                self.sym("}")?;
                break;
            }
        }
        Ok(Shape::Other)
    }

    fn variant_type(&mut self, open: bool) -> Result<Shape, Error> {
        self.sym("<")?;
        let mut v = Variant { cases: Vec::new(), open, spread: false };
        if self.eat_sym(">") {
            return Ok(Shape::Variant(v));
        }
        self.eat_sym("|");
        loop {
            self.attributes()?;
            if self.spread()? {
                v.spread = true;
            } else {
                let tag = self.up()?;
                let mut args = Vec::new();
                while self.starts_atom_at(self.i) {
                    let named = matches!(self.peek(), Tok::Up(_));
                    let text = if let Tok::Up(t) = self.peek() { t.clone() } else { String::new() };
                    self.atom()?;
                    args.push(if named { text } else { "?".to_string() }); // a compound type: only skipped
                }
                v.cases.push(Case { tag, args });
            }
            if !self.eat_sym("|") {
                break;
            }
        }
        self.sym(">")?;
        Ok(Shape::Variant(v))
    }

    /// `...Name`, one token.
    fn spread(&mut self) -> Result<bool, Error> {
        if !self.eat_sym("...") {
            return Ok(false);
        }
        self.glued("a spread")?;
        self.up()?;
        Ok(true)
    }

    /// `@name` or `@name(value, …)`: metadata, parsed and dropped.
    fn attributes(&mut self) -> Result<(), Error> {
        while self.eat_sym("@") {
            self.glued("an attribute")?;
            match self.bump() {
                Tok::Low(_) => {}
                _ => {
                    self.i -= 1;
                    return self.fail("an attribute name");
                }
            }
            if self.is_sym("(") && !self.spaced() {
                self.bump();
                self.values(")")?;
            }
        }
        Ok(())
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

    /// `Tag` or `Tag(sub, …)`: parentheses hold at least one sub.
    fn binder(&mut self) -> Result<Binder, Error> {
        let tag = self.up()?;
        let subs =
            if self.eat_sym("(") { self.list(")", Self::sub)? } else { return Ok(Binder { tag, subs: Vec::new() }) };
        if subs.is_empty() {
            return self.fail("a name, `_` or a binder in the parentheses");
        }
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

    /// `value ( "," value )* [ "," ] close`: a payload or an attribute's arguments
    /// (spec/grammar.ebnf). `Tag()` has no value, so it fails here.
    fn values(&mut self, close: &str) -> Result<Vec<Value>, Error> {
        let mut out = vec![self.value()?];
        while self.eat_sym(",") {
            if self.eat_sym(close) {
                return Ok(out);
            }
            out.push(self.value()?);
        }
        self.sym(close)?;
        Ok(out)
    }

    /// A haus value (spec/grammar.ebnf, `value`): an example of the type.
    fn value(&mut self) -> Result<Value, Error> {
        match self.peek().clone() {
            Tok::Up(tag) => {
                let line = self.line();
                self.bump();
                let same_line = self.line() == line;
                if same_line && self.is_sym("(") {
                    self.bump();
                    Ok(Value::Tag(tag, self.values(")")?))
                } else if same_line && self.is_sym("{") {
                    Ok(Value::Tag(tag, vec![self.value()?]))
                } else {
                    Ok(Value::Tag(tag, Vec::new()))
                }
            }
            Tok::Str(_) => self.string().map(Value::Str),
            Tok::Low(w) if w == "x" && matches!(self.peek2(), Tok::Str(_)) && !self.toks[self.i + 1].spaced => {
                self.bump();
                let bytes = self.string()?;
                let hex: String = bytes.chars().filter(|c| *c != ' ' && *c != '\t').collect();
                if !hex.len().is_multiple_of(2) || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
                    return self.err(Code::Syntax, "not a byte string");
                }
                Ok(Value::Bytes)
            }
            Tok::Sym("[") => {
                self.bump();
                let mut items = Vec::new();
                while !self.eat_sym("]") {
                    items.push(self.value()?);
                    if !self.eat_sym(",") {
                        self.sym("]")?;
                        break;
                    }
                }
                Ok(Value::Array(items))
            }
            Tok::Sym("{") => {
                self.bump();
                let mut fields = Vec::new();
                while !self.eat_sym("}") {
                    let key = match self.bump() {
                        Tok::Low(k) | Tok::Str(k) => k,
                        _ => {
                            self.i -= 1;
                            return self.fail("a key");
                        }
                    };
                    self.sym(":")?;
                    fields.push((key, self.value()?));
                    if !self.eat_sym(",") {
                        self.sym("}")?;
                        break;
                    }
                }
                Ok(Value::Record(fields))
            }
            Tok::Sym("-") => {
                self.bump();
                self.glued("a number")?;
                self.number().map(|n| Value::Num(format!("-{n}")))
            }
            _ => self.number().map(Value::Num),
        }
    }

    /// A haus number (spec/grammar.ebnf `number`), not directly followed by
    /// `[A-Za-z0-9_.]`.
    fn number(&mut self) -> Result<String, Error> {
        let text = match self.peek().clone() {
            Tok::Num(n) => n.to_string(),
            Tok::OtherNum(n) if haus_number(&n) => n,
            Tok::OtherNum(n) => return self.err(Code::Syntax, &format!("{n} is not a haus number")),
            _ => return self.fail("a value"),
        };
        self.bump();
        let follows = matches!(
            self.peek(),
            Tok::Low(_) | Tok::Up(_) | Tok::Num(_) | Tok::OtherNum(_) | Tok::Sym("..") | Tok::Sym("...")
        );
        if follows && !self.spaced() {
            return self.err(Code::Syntax, &format!("a number is directly followed by {:?}", self.peek()));
        }
        Ok(text)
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
            Tok::Low(_) => {
                let n = self.name()?;
                self.refs.push((n.clone(), self.depth));
                Ok(Pat::Ref(n))
            }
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
                    Ok(Pat::Cap(Box::new(Capture { name, body, range, level: p.depth })))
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
                    if lits.is_empty() {
                        return self.fail("a literal (a set has at least one)");
                    }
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
            // `-5` is one literal (one node, no level); `-x` and `-(5)` are a unary minus.
            Tok::Sym("-") if matches!(self.peek2(), Tok::Num(_)) => {
                self.bump();
                self.num().map(|n| Expr::Num(-n))
            }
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
                Ok(Expr::Group(Box::new(e)))
            }
            Tok::Low(w) if (w == "has" || w == "len") && self.peek2() == &Tok::Sym("(") => {
                // Calls by the grammar; their arguments are checked in step 3.
                // `len(…)` counts a nesting level with its arguments; `has(…)` none.
                self.bump();
                self.bump();
                let args =
                    if w == "len" { self.nested(|p| p.list(")", Self::expr))? } else { self.list(")", Self::expr)? };
                Ok(Expr::Call(w, args))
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

/// `decimal | hex | binary` of spec/grammar.ebnf, without the sign.
fn haus_number(s: &str) -> bool {
    // Digits of a kind, `_` only between two of them.
    fn run(s: &str, ok: fn(char) -> bool) -> bool {
        let cs: Vec<char> = s.chars().collect();
        !cs.is_empty()
            && ok(cs[0])
            && ok(cs[cs.len() - 1])
            && cs.iter().all(|&c| ok(c) || c == '_')
            && !s.contains("__")
    }
    let digit = |c: char| c.is_ascii_digit();
    if let Some(h) = s.strip_prefix("0x") {
        return run(h, |c| c.is_ascii_hexdigit());
    }
    if let Some(b) = s.strip_prefix("0b") {
        return run(b, |c| c == '0' || c == '1');
    }
    let (mantissa, exp) = match s.find(['e', 'E']) {
        Some(k) => (&s[..k], Some(&s[k + 1..])),
        None => (s, None),
    };
    let (int, frac) = match mantissa.split_once('.') {
        Some((i, f)) => (i, Some(f)),
        None => (mantissa, None),
    };
    let int_ok = int == "0" || (run(int, digit) && !int.starts_with('0'));
    let frac_ok = frac.is_none_or(|f| run(f, digit));
    let exp_ok = exp.is_none_or(|e| run(e.strip_prefix(['+', '-']).unwrap_or(e), digit));
    int_ok && frac_ok && exp_ok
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
