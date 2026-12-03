//! The syntax tree of a rules file, as parsed.

pub type Line = u32;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ClassName {
    Digit,
    Upper,
    Lower,
    Alpha,
    Alnum,
}

#[derive(Clone, Debug)]
pub enum Pat {
    /// A quoted string: its code points in sequence (`""` is the empty text).
    Lit(Vec<char>),
    /// `"a".."f"`: the ends as written (each must be one character).
    Range(String, String),
    Class(ClassName),
    Seq(Vec<Pat>),
    Alt(Vec<Pat>),
    Opt(Box<Pat>),
    /// `p*`, `p*n`, `p*n..m`, `p*n..`: at least `min`, at most `max` (`None`: no bound).
    Rep(Box<Pat>, u32, Option<u32>),
    Cap(Box<Capture>),
    Ref(String),
}

#[derive(Clone, Debug)]
pub struct Capture {
    pub name: String,
    pub body: Pat,
    pub range: Option<(Expr, Expr)>,
    /// The source nesting its range's ends stand at (the capture's own level).
    pub level: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BinOp {
    Add,
    Sub,
    Mul,
    Div,
    Mod,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CmpOp {
    Eq,
    Ne,
    Lt,
    Le,
    Gt,
    Ge,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Lit {
    Num(i64),
    Str(String),
}

#[derive(Clone, Debug)]
pub enum Expr {
    Num(i64),
    Str(String),
    Var(String),
    Call(String, Vec<Expr>),
    Default(String, Lit),
    Neg(Box<Expr>),
    /// `( e )`: kept, since `(3)` is not a literal and `(len(c) <= 3)` not the bare form.
    Group(Box<Expr>),
    Bin(BinOp, Box<Expr>, Box<Expr>),
    Cmp(CmpOp, Box<Expr>, Box<Expr>),
    InRange(Box<Expr>, Box<Expr>, Box<Expr>),
    InSet(Box<Expr>, Vec<Lit>),
    Not(Box<Expr>),
    And(Box<Expr>, Box<Expr>),
    Or(Box<Expr>, Box<Expr>),
    If(Box<Expr>, Box<Expr>, Box<Expr>),
}

#[derive(Clone, Debug)]
pub enum Test {
    Is(String, Pat),
    Expr(Expr),
}

#[derive(Clone, Debug)]
pub struct Cond {
    pub test: Test,
    pub otherwise: Option<String>,
    pub line: Line,
}

#[derive(Clone, Debug)]
pub struct FnDef {
    pub name: String,
    pub params: Vec<String>,
    pub body: Expr,
    pub line: Line,
    /// The deepest nesting of its expressions (checked in step 4, not while parsing).
    pub depth: u32,
}

#[derive(Clone, Debug)]
pub struct PatDef {
    pub name: String,
    pub body: Pat,
    pub conds: Vec<Cond>,
    pub line: Line,
    pub depth: u32,
    /// Each reference to a named pattern or character set, with the source nesting where it stands
    /// (calls are followed in the expressions themselves).
    pub refs: Vec<(String, u32)>,
}

#[derive(Clone, Debug)]
pub enum Sub {
    Skip,
    Name(String),
    Binder(Binder),
}

#[derive(Clone, Debug)]
pub struct Binder {
    pub tag: String,
    pub subs: Vec<Sub>,
}

#[derive(Clone, Debug)]
pub struct Clause {
    pub binder: Binder,
    pub conds: Vec<Cond>,
    pub line: Line,
}

/// A case of a variant: its tag and its payload's type names (`?` for a compound type).
#[derive(Clone, Debug)]
pub struct Case {
    pub tag: String,
    pub args: Vec<String>,
}

/// A variant type: its own cases (not those copied by a spread).
#[derive(Clone, Debug)]
pub struct Variant {
    pub cases: Vec<Case>,
    /// Open (`< … >`): other tags are unknown values, with any payload.
    pub open: bool,
    /// It copies cases from another type (`...Name`), which this file doesn't list.
    pub spread: bool,
}

#[derive(Clone, Debug)]
pub enum Shape {
    Variant(Variant),
    /// Anything else (records, applications, `Stream …`): read loosely, never a rule type.
    Other,
}

#[derive(Clone, Debug)]
pub enum Value {
    /// A tag and its payload (`Tag { … }` is `Tag({ … })`).
    Tag(String, Vec<Value>),
    Str(String),
    Num(String),
    Bytes,
    Array(Vec<Value>),
    Record(Vec<(String, Value)>),
}

#[derive(Clone, Debug)]
pub struct Example {
    pub ok: bool,
    pub value: Value,
    pub line: Line,
}

#[derive(Clone, Debug)]
pub struct TypeDef {
    pub name: String,
    pub params: Vec<String>,
    pub shape: Shape,
    pub by: Option<String>,
    pub clauses: Vec<Clause>,
    /// Each `where tag is PATTERN [otherwise "…"]`, as written (a type may have one, §4.3).
    pub tag_clauses: Vec<Cond>,
    pub examples: Vec<Example>,
    pub line: Line,
    /// The deepest nesting of its clauses' patterns and expressions.
    pub depth: u32,
    /// Each reference to a named pattern or character set, with the source nesting where it stands
    /// (calls are followed in the expressions themselves).
    pub refs: Vec<(String, u32)>,
}

/// One item of a `chars` definition: a character, a range, or a character set.
#[derive(Clone, Debug)]
pub enum ClassItem {
    Char(String),
    Range(String, String),
    Class(String),
}

#[derive(Clone, Debug)]
pub struct ClassDef {
    pub name: String,
    pub items: Vec<ClassItem>,
    pub line: Line,
}

/// `import MODULE (Type, …)`: read, never resolved here.
#[derive(Clone, Debug)]
pub struct Import {
    pub module: String,
    pub names: Vec<String>,
    pub line: Line,
}

#[derive(Clone, Debug)]
pub enum Item {
    Import(Import),
    Fn(FnDef),
    Pattern(PatDef),
    Class(ClassDef),
    Type(TypeDef),
}
