//! One schema file (`.schema.haus`): syntax tree and parser, following
//! spec/grammar.ebnf. Parsing builds the tree; `check` then reports what
//! the grammar allows but the spec doesn't (duplicates, `closed < >`,
//! attributes with the wrong arguments). The tree is the text: a spread
//! (`< ...UserEvent | Ping >`) stays where it is written.
//!
//! What names stand for (spreads, arities, imports, recursion) is checked
//! when the file is loaded, by [`Schema`](crate::Schema).
//!
//! The rule language (spec/rules.md) is read where it stands: `chars`, `fn`
//! and `pattern` definitions, and a type's rule after its definition (`by …`),
//! by the reader of [`rulelang::syntax`](crate::rulelang::syntax), into
//! [`File::rules`] and [`TypeDef::rule`]. Their load checks run when a
//! schema is loaded.

use crate::lexical::{blanks, closing, string};
use crate::packages::is_package_name;
use crate::rulelang::syntax::{self as rules, RuleSyntax, is_rule_word};
use crate::{MAX_TEXT, MAX_WARNINGS, is_long, quote, quote_module, unshowable};
use haus::{ErrorCode as Code, Value};
use std::collections::HashSet;
use std::fmt;
use std::sync::Arc;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    /// Which mistake it is (spec §17).
    pub code: Code,
    pub reason: String,
    pub line: usize,
    pub column: usize,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}:{}: {}", self.line, self.column, self.reason)
    }
}

impl std::error::Error for Error {}

/// Why the version in a package import (`@haus-fmt/money@1.1`) isn't a major
/// version, `@N` without leading zeros (spec §13.3); None if it is one, or
/// the import names none.
pub fn import_version(module: &str) -> Option<String> {
    let (name, version) = module.strip_prefix('@')?.split_once('@')?;
    let digits = version.find(|c: char| !c.is_ascii_digit()).map_or(version, |end| &version[..end]);
    let major = digits.trim_start_matches('0');
    let major = if major.is_empty() { "0" } else { major };
    let rest = &version[digits.len()..];
    let (shown, like) = (quote_module(module), |major: &str| quote_module(&format!("@{name}@{major}")));
    if digits.is_empty() || !(rest.is_empty() || rest.starts_with('.')) {
        Some(format!("{shown}: expected a major version after '@', like {}", like("1")))
    } else if !rest.is_empty() {
        Some(format!("{shown}: an import names only the major version ({})", like(major)))
    } else if digits.len() != major.len() {
        Some(format!("{shown}: a major version has no leading zeros ({})", like(major)))
    } else {
        None
    }
}

/// The package a package import names, without its `@major`: `@haus-fmt/money` for `@haus-fmt/money@1`.
pub fn package(module: &str) -> &str {
    match module.get(1..).and_then(|m| m.find('@')) {
        Some(at) => &module[..at + 1],
        None => module,
    }
}

/// The hint for an [`import_version`] error (None for other errors).
pub fn import_version_hint(reason: &str) -> Option<&'static str> {
    if reason.contains("an import names only the major version") {
        Some(
            "An import names only the major version (`@1`); the minimum minor goes in your package manager's dependency range.",
        )
    } else if reason.contains("a major version has no leading zeros") {
        Some("Write the major version without leading zeros (`@1`).")
    } else if reason.contains("expected a major version after '@'") {
        Some("An import names only the major version (`@1`), or none.")
    } else {
        None
    }
}

/// What an import of the former package `@haus-fmt/uuid` that nothing gives
/// adds to its `import-not-found` (spec §13.2): its type is in std/uuid now.
pub const UUID_MOVED: &str = "@haus-fmt/uuid is no longer a package: its type Uuid is in the standard module std/uuid";

/// The hint for an `import-not-found` error of an import of `@haus-fmt/uuid`
/// ([`UUID_MOVED`]); None for other errors.
pub fn uuid_moved_hint(reason: &str) -> Option<String> {
    reason.contains(UUID_MOVED).then(|| "Import std/uuid instead: import std/uuid (Uuid).".to_owned())
}

/// An error at byte offset `pos` of `text`.
pub fn error(text: &str, pos: usize, code: Code, reason: impl Into<String>) -> Error {
    let before = &text[..pos.min(text.len())];
    let line = before.matches('\n').count() + 1;
    let column = before.rsplit('\n').next().map_or(0, |l| l.chars().count()) + 1;
    Error { code, reason: reason.into(), line, column }
}

// ── syntax tree ──────────────────────────────────────────────

/// The prelude (spec §14): built-in types and their number of parameters.
/// A schema can't redefine them.
pub const PRELUDE: &[(&str, usize)] = &[
    ("Bool", 0),
    ("Maybe", 1),
    ("Result", 2),
    ("String", 0),
    ("Bytes", 0),
    ("Array", 1),
    ("Map", 1),
    ("Int", 0),
    ("Int8", 0),
    ("Int16", 0),
    ("Int32", 0),
    ("Int64", 0),
    ("UInt8", 0),
    ("UInt16", 0),
    ("UInt32", 0),
    ("UInt64", 0),
    ("Float32", 0),
    ("Float64", 0),
    ("Decimal", 0),
    ("Any", 0),
    ("Secret", 1),
    ("Stream", 1),
];

/// The types of std/time (spec §13.2).
pub const STD_TIME: [&str; 8] =
    ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"];

/// `unknown type Money`, with how to import it if it's a well-known type.
pub fn unknown_type(name: &str) -> String {
    match name {
        "Money" | "Currency" => format!(
            "unknown type {name} (import it with: import @haus-fmt/money ({name}), and install @haus-fmt/money with your package manager)"
        ),
        "LatLng" | "BBox" => format!(
            "unknown type {name} (import it with: import @haus-fmt/geo ({name}), and install @haus-fmt/geo with your package manager)"
        ),
        "Url" | "HttpUrl" | "Email" | "Ipv4" | "Ipv6" | "Ip" => format!(
            "unknown type {name} (import it with: import @haus-fmt/net ({name}), and install @haus-fmt/net with your package manager)"
        ),
        "Uuid" => format!("unknown type {name} (import it with: import std/uuid ({name}))"),
        _ if STD_TIME.contains(&name) => format!("unknown type {name} (import it with: import std/time ({name}))"),
        _ => format!("unknown type {}", quote(name)),
    }
}

#[derive(Debug, Clone)]
pub struct File {
    pub imports: Vec<Import>,
    pub types: Vec<TypeDef>,
    /// What is allowed but probably not meant: unknown attributes, the first
    /// [`MAX_WARNINGS`] in source order.
    pub warnings: Vec<Fail>,
    /// How many more there are.
    pub warnings_left_out: usize,
    /// The rule language's definitions (`chars`, `fn`, `pattern`) in source
    /// order, and the trees of every rule of the file.
    pub rules: RuleSyntax,
}

#[derive(Debug, Clone)]
pub struct Import {
    pub module: String,
    pub names: Vec<(String, usize)>,
    pub pos: usize,
}

#[derive(Debug, Clone)]
pub struct TypeDef {
    pub name: String,
    pub params: Vec<String>,
    pub ty: Ty,
    pub pos: usize,
    /// The `//` lines directly above.
    pub doc: Arc<str>,
    pub attrs: Vec<Attribute>,
    /// Its type is a variant written directly, not in parentheses: where a
    /// rule may stand (spec/rules.md §2.2).
    pub direct: bool,
    /// Its rule in the rule language, if it has one.
    pub rule: Option<Box<rules::Rule>>,
}

/// `@deprecated("use email")`: information for tools, never for decoding (spec §14).
#[derive(Debug, Clone)]
pub struct Attribute {
    pub name: String,
    /// The arguments (none without parentheses), or what is wrong with them.
    pub args: Result<Vec<Value>, Fail>,
    pub pos: usize,
}

/// The attributes this version of haus defines (spec §14).
const DEFINED_ATTRIBUTES: &[&str] = &["deprecated"];

/// Whether `attrs` mark something deprecated, and the message if there is one.
pub fn deprecation(attrs: &[Attribute]) -> Option<Option<&str>> {
    attrs.iter().find(|a| a.name == "deprecated").map(|a| match a.args.as_deref() {
        Ok([Value::String(why)]) => Some(why.as_str()),
        _ => None,
    })
}

#[derive(Debug, Clone)]
pub enum Ty {
    /// A named type, applied to arguments: `Array Point`, `Int`.
    Name { name: String, args: Vec<Ty>, pos: usize },
    /// A type parameter: `a`.
    Param { name: String, pos: usize },
    Record {
        closed: bool,
        fields: Vec<Field>,
        /// `...Name`, in order.
        spreads: Vec<Spread>,
        pos: usize,
    },
    Variant {
        closed: bool,
        cases: Vec<Case>,
        /// `...Name`, in order.
        spreads: Vec<Spread>,
        pos: usize,
    },
}

/// `...Name`: the fields or tags of the named type, copied in where it is
/// written. `at` is how many own fields or cases come before it.
#[derive(Debug, Clone)]
pub struct Spread {
    pub name: String,
    pub at: usize,
    pub pos: usize,
}

impl Ty {
    pub fn pos(&self) -> usize {
        match self {
            Ty::Name { pos, .. } | Ty::Param { pos, .. } | Ty::Record { pos, .. } | Ty::Variant { pos, .. } => *pos,
        }
    }
}

/// As written in a schema, for messages: `Array (Maybe Int)`, `{ … }`.
impl fmt::Display for Ty {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Ty::Name { name, args, .. } => {
                f.write_str(name)?;
                args.iter().try_for_each(|a| match a {
                    Ty::Name { args, .. } if !args.is_empty() => write!(f, " ({a})"),
                    _ => write!(f, " {a}"),
                })
            }
            Ty::Param { name, .. } => f.write_str(name),
            Ty::Record { closed, .. } => f.write_str(if *closed { "closed { … }" } else { "{ … }" }),
            Ty::Variant { closed, .. } => f.write_str(if *closed { "closed < … >" } else { "< … >" }),
        }
    }
}

#[derive(Debug, Clone)]
pub struct Field {
    pub key: String,
    pub optional: bool,
    pub ty: Ty,
    pub pos: usize,
    pub attrs: Vec<Attribute>,
}

#[derive(Debug, Clone)]
pub struct Case {
    pub tag: String,
    /// `Tag A B`: positional; `Tag { … }`: one record.
    pub payload: Vec<Ty>,
    /// Set in a copy that a spread made, where a type parameter stood for the
    /// one argument: no record case, whatever the argument is now (spec §15).
    pub positional: bool,
    pub pos: usize,
    pub attrs: Vec<Attribute>,
}

/// Why a schema's text is `file-too-large`, if it has more than 1 MiB (spec §13.3).
pub(crate) fn too_large(text: &str) -> Option<String> {
    let bytes = text.len();
    (bytes as u64 > crate::MAX_FILE).then(|| format!("the schema has {bytes} bytes, more than 1 MiB"))
}

/// Parse and check a schema file, of at most 1 MiB (`file-too-large`).
pub fn parse(text: &str) -> Result<File, Error> {
    if let Some(reason) = too_large(text) {
        return Err(error(text, 0, Code::FileTooLarge, reason));
    }
    let at = |(pos, code, reason): Fail| error(text, pos, code, reason);
    let file = read(text)?;
    let (warnings, warnings_left_out) = check(&file).map_err(at)?;
    Ok(File { warnings, warnings_left_out, ..file })
}

/// [`parse`] for the batch format of the rule language's differential
/// runners (test-suite/rules/formats.md, Appendix A), which reports no error of core §14
/// when it loads a file: the first one of the file as it is written comes
/// beside it. An import of no type is no import (grammar.ebnf).
pub(crate) fn parse_for_rules(text: &str) -> Result<(File, Option<Fail>), Error> {
    let file = read(text)?;
    if let Some(imp) = file.imports.iter().find(|imp| imp.names.is_empty()) {
        return Err(error(text, imp.pos, Code::SchemaSyntax, "an import names at least one type"));
    }
    let wrong = check(&file).err();
    Ok((file, wrong))
}

/// The file as it is written: its syntax only. The first mistake in source
/// order: blanks, strings and nesting are checked as they are read.
fn read(text: &str) -> Result<File, Error> {
    // Reserved for a version directive at the start of the file (after an optional BOM, spec §10, §14).
    let start = if text.starts_with('\u{feff}') { 3 } else { 0 };
    if text[start..].starts_with("#haus") {
        return Err(error(
            text,
            start,
            Code::VersionDirective,
            "the file starts with a version directive (#haus): it needs a newer version of haus",
        ));
    }
    let at = |(pos, code, reason): Fail| error(text, pos, code, reason);
    let parser = Parser { text, at: start, depth: 0, rules: RuleSyntax::default() };
    let file = parser.file().map_err(at)?;
    definition_names(&file).map_err(at)?;
    Ok(File { types: with_docs(text, file.types), ..file })
}

/// The types with their doc comments: the lines above each, read once for
/// all the types that stand on one line.
fn with_docs(text: &str, types: Vec<TypeDef>) -> Vec<TypeDef> {
    let (mut line, mut doc) = (None, Arc::<str>::from(""));
    // Where the line of the last type starts, and how far the text was looked through for it.
    let (mut start, mut seen) = (0, 0);
    let with_doc = |d: TypeDef| {
        let pos = d.attrs.first().map_or(d.pos, |a| a.pos);
        if let Some(n) = text[seen..pos].rfind('\n') {
            start = seen + n + 1;
        }
        seen = pos;
        if line != Some(start) {
            (line, doc) = (Some(start), doc_comment(&text[..start]).into());
        }
        TypeDef { doc: doc.clone(), ..d }
    };
    types.into_iter().map(with_doc).collect()
}

/// The same file without its attributes: they never change decoding (spec §15).
pub fn without_attributes(file: File) -> File {
    fn ty(t: &mut Ty) {
        match t {
            Ty::Name { args, .. } => args.iter_mut().for_each(ty),
            Ty::Param { .. } => {}
            Ty::Record { fields, .. } => fields.iter_mut().for_each(|f| {
                f.attrs.clear();
                ty(&mut f.ty);
            }),
            Ty::Variant { cases, .. } => cases.iter_mut().for_each(|c| {
                c.attrs.clear();
                c.payload.iter_mut().for_each(ty);
            }),
        }
    }
    let types = file
        .types
        .into_iter()
        .map(|mut d| {
            d.attrs.clear();
            ty(&mut d.ty);
            d
        })
        .collect();
    File { types, warnings: vec![], warnings_left_out: 0, ..file }
}

/// The code of a syntax error, by what was expected there (spec §17).
fn syntax_code(expected: &str) -> Code {
    match expected {
        ATTRIBUTE_PAREN => Code::AttributeSpace,
        _ => Code::SchemaSyntax,
    }
}

const ATTRIBUTE_NAME: &str = "an attribute name after '@': @deprecated";
const ATTRIBUTE_PAREN: &str = "'(' right after the attribute's name, without a space";
const SPREAD_ONE_WORD: &str = "the type name right after '...' (...Name is one word)";
const ITEM: &str = "'type', 'import', 'chars', 'fn' or 'pattern'";
const NOT_A_PATH: &str = "a file path: ./ or ../ (repeated), then names of A-Z, a-z, 0-9, _, . and - that don't \
                          start or end with '.', with one '/' between them and none at the end";

/// What the parser stopped at, for messages.
fn found(rest: &str) -> String {
    let word = rest.bytes().take_while(is_word).count();
    match rest.chars().next() {
        None => "end of file".into(),
        Some(_) if word > 0 => format!("'{}'", quote(&rest[..word])),
        Some(c) if c.is_ascii() => format!("{c:?}"),
        Some(c) => format!("'{}'", quote(&c.to_string())),
    }
}

// ── grammar ──────────────────────────────────────────────────

/// The words of schema files, no type parameters: `open` is kept for later (grammar `param`).
const KEYWORDS: [&str; 4] = ["type", "import", "closed", "open"];

/// The deepest nesting of parentheses, records and variants in a type (as in every binding).
const MAX_TYPE_NESTING: usize = 128;

/// Whether a word goes on with `b`: `[A-Za-z0-9_]`.
fn is_word(b: &u8) -> bool {
    b.is_ascii_alphanumeric() || *b == b'_'
}

/// Reads a file by recursive descent, a level of the call stack for each
/// level of a type, at most [`MAX_TYPE_NESTING`] (their frames are kept
/// small: a file of any types fits a stack of 512 KiB). Its place is always
/// at a token, or at the end: the blanks before it are read, and checked.
///
/// The rule language's parts are read by its own reader, which starts at
/// the parser's place and gives back where it ends.
struct Parser<'t> {
    text: &'t str,
    at: usize,
    /// How many parentheses, records and variants of the type being read are open.
    depth: usize,
    rules: RuleSyntax,
}

impl<'t> Parser<'t> {
    fn rest(&self) -> &'t str {
        &self.text[self.at..]
    }

    fn starts_with(&self, s: &str) -> bool {
        self.rest().starts_with(s)
    }

    /// Goes on `n` bytes further, after the blanks there.
    fn skip(&mut self, n: usize) -> Result<(), Fail> {
        self.at = blanks(self.text, self.at + n)?;
        Ok(())
    }

    /// The error of a place where `what` should be.
    fn fail<T>(&self, what: &str) -> Result<T, Fail> {
        // A '/' that doesn't start a comment, where whitespace may be: as in data (§14).
        // Whatever follows `...` or an `@` without a name, a comment too, is their mistake.
        if self.starts_with("/") && ![SPREAD_ONE_WORD, ATTRIBUTE_NAME].contains(&what) {
            return Err((self.at, Code::StraySlash, "unexpected '/' (comments are // or /* */)".into()));
        }
        Err((self.at, syntax_code(what), format!("expected {what}, found {}", found(self.rest()))))
    }

    fn eat(&mut self, s: &str) -> Result<bool, Fail> {
        match self.starts_with(s) {
            true => self.skip(s.len()).map(|()| true),
            false => Ok(false),
        }
    }

    fn sym(&mut self, s: &str) -> Result<(), Fail> {
        match self.eat(s)? {
            true => Ok(()),
            false => self.fail(&format!("'{s}'")),
        }
    }

    /// The word at this place, if it starts with a character that `first` takes.
    fn peek(&self, first: impl Fn(u8) -> bool) -> Option<&'t str> {
        let rest = self.rest();
        let starts = rest.bytes().next().is_some_and(|b| is_word(&b) && first(b));
        starts.then(|| &rest[..rest.bytes().take_while(is_word).count()])
    }

    fn eat_keyword(&mut self, w: &str) -> Result<bool, Fail> {
        match self.peek(|_| true) == Some(w) {
            true => self.skip(w.len()).map(|()| true),
            false => Ok(false),
        }
    }

    /// A type name or tag: `Money`.
    fn upper(&mut self) -> Result<Option<String>, Fail> {
        self.word(|b| b.is_ascii_uppercase())
    }

    /// A lower-case word, keywords included (record keys may be `type`).
    fn lower(&mut self) -> Result<Option<String>, Fail> {
        self.word(|b| b.is_ascii_lowercase() || b == b'_')
    }

    fn word(&mut self, first: impl Fn(u8) -> bool) -> Result<Option<String>, Fail> {
        let Some(w) = self.peek(first) else { return Ok(None) };
        self.skip(w.len())?;
        Ok(Some(w.to_owned()))
    }

    fn type_name(&mut self) -> Result<String, Fail> {
        match self.upper()? {
            Some(name) => Ok(name),
            None => self.fail("a type name"),
        }
    }

    /// A type parameter: a lower-case word that isn't a keyword. One starting
    /// with `_` is read too, for [`check`] to say what is wrong with it.
    fn param(&mut self) -> Result<Option<String>, Fail> {
        match self.peek(|b| b.is_ascii_lowercase() || b == b'_') {
            Some(w) if !KEYWORDS.contains(&w) && !is_rule_word(w) => self.lower(),
            _ => Ok(None),
        }
    }

    // ── definitions ─────────────────────────────────────────────

    fn file(mut self) -> Result<File, Fail> {
        self.skip(0)?;
        let (mut imports, mut types) = (vec![], vec![]);
        while self.at < self.text.len() {
            let pos = self.at;
            let attrs = self.attributes()?;
            match self.peek(|_| true) {
                Some("type") => types.push(self.typedef(attrs)?),
                _ if !attrs.is_empty() => return self.fail("'type' after the attributes"),
                Some("import") if !types.is_empty() || !self.rules.definitions.is_empty() => {
                    let reason = "the imports come first: move this one above the definitions";
                    return Err((pos, Code::SchemaSyntax, reason.into()));
                }
                Some("import") => {
                    self.skip("import".len())?;
                    imports.push(self.import(pos)?);
                }
                Some("chars" | "fn" | "pattern") => {
                    let def = self.rule_part(rules::read_definition)?;
                    self.rules.definitions.push(def);
                }
                _ => return self.fail(ITEM),
            }
        }
        Ok(File { imports, types, warnings: vec![], warnings_left_out: 0, rules: self.rules })
    }

    /// A part of the rule language, read by its reader at this place, which
    /// `read` gives back with where the text after it starts.
    fn rule_part<T>(
        &mut self,
        read: impl FnOnce(&str, usize, &mut rules::Ast) -> Result<(T, usize), Fail>,
    ) -> Result<T, Fail> {
        let (part, end) = read(self.text, self.at, &mut self.rules.ast)?;
        self.at = end;
        Ok(part)
    }

    /// An import, after its keyword at `pos`.
    fn import(&mut self, pos: usize) -> Result<Import, Fail> {
        let module = self.module()?;
        self.sym("(")?;
        // At least one name, which `check` says.
        let mut names = vec![];
        loop {
            let at = self.at;
            let Some(name) = self.upper()? else { break };
            names.push((name, at));
            if !self.eat(",")? {
                break;
            }
        }
        if names.is_empty() {
            self.eat(",")?;
        }
        self.sym(")")?;
        Ok(Import { module, names, pos })
    }

    fn module(&mut self) -> Result<String, Fail> {
        let rest = self.rest();
        let run = |of: &str, more: &str| {
            let more = |b: &u8| b.is_ascii_alphanumeric() || more.as_bytes().contains(b);
            of.len() + rest[of.len()..].bytes().take_while(more).count()
        };
        // A package's version may hold `~` (`@a/b@1~x`, an `import-version`); a
        // file path can't (grammar `path`): `./a~b` ends before it.
        let len = match rest.as_bytes() {
            [b'@', ..] => run("@", "_.-/@~"),
            // One that starts with `.` and is no path otherwise (`.../a`) is an
            // unknown module, said when it is resolved.
            [b'.', ..] => {
                let len = run(".", "_.-/");
                if (rest.starts_with("./") || rest.starts_with("../")) && !is_path(&rest[..len]) {
                    return self.fail(NOT_A_PATH);
                }
                len
            }
            _ if rest.starts_with("std/") && rest[4..].starts_with(|c: char| c.is_ascii_lowercase() || c == '_') => {
                run("std/", "_")
            }
            _ => 0,
        };
        if len < 2 {
            return self.fail("a module (std/time, @org/name, ./file)");
        }
        self.skip(len)?;
        Ok(rest[..len].to_owned())
    }

    fn typedef(&mut self, attrs: Vec<Attribute>) -> Result<TypeDef, Fail> {
        self.skip("type".len())?;
        let pos = self.at;
        let name = self.type_name()?;
        let mut params = vec![];
        while let Some(p) = self.param()? {
            params.push(p);
        }
        self.sym("=")?;
        let paren = self.starts_with("(");
        let ty = self.ty()?;
        let direct = !paren && matches!(ty, Ty::Variant { .. });
        // A rule after the type (spec/rules.md §4): `by …`.
        let rule = match self.peek(|_| true) {
            Some("by") => Some(Box::new(self.rule_part(rules::read_rule)?)),
            _ => None,
        };
        // The doc comment is filled in by `read`, once the file is.
        Ok(TypeDef { name, params, ty, pos, doc: "".into(), attrs, direct, rule })
    }

    // ── attributes ──────────────────────────────────────────────

    /// The attributes at this place.
    fn attributes(&mut self) -> Result<Vec<Attribute>, Fail> {
        let mut attrs = vec![];
        while self.starts_with("@") {
            attrs.push(self.attribute()?);
        }
        Ok(attrs)
    }

    /// `@name` or `@name(value, …)`. The arguments are haus values, read by
    /// the data parser; what is wrong with them is reported by [`check`].
    fn attribute(&mut self) -> Result<Attribute, Fail> {
        let pos = self.at;
        self.at += 1;
        let Some(name) = self.peek(|b| b.is_ascii_lowercase() || b == b'_') else {
            return self.fail(ATTRIBUTE_NAME);
        };
        let name = name.to_owned();
        let open = self.at + name.len();
        if self.text.as_bytes().get(open) != Some(&b'(') {
            self.skip(name.len())?;
            // `@deprecated ("x")` would be an attribute without arguments, then `("x")`.
            if self.starts_with("(") {
                self.at = open;
                return self.fail(ATTRIBUTE_PAREN);
            }
            return Ok(Attribute { name, args: Ok(vec![]), pos });
        }
        let b = self.text.as_bytes();
        let Some(close) = closing(b, open).filter(|&close| b[close] == b')') else {
            return Err(unclosed_arguments(self.text, &name, open));
        };
        let args = match arguments(&self.text[open + 1..close]) {
            Ok(args) if args.is_empty() => Err((
                open,
                Code::AttributeArguments,
                format!("empty parentheses: write @{} without them", quote(&name)),
            )),
            Ok(args) => Ok(args),
            Err(e) => Err((open + e.offset, e.code, format!("in the arguments of @{}: {}", quote(&name), e.reason))),
        };
        self.at = close;
        self.skip(1)?;
        Ok(Attribute { name, args, pos })
    }

    // ── types ───────────────────────────────────────────────────

    /// `Name atom* | atom`.
    fn ty(&mut self) -> Result<Ty, Fail> {
        let pos = self.at;
        if let Some(name) = self.upper()? {
            return Ok(Ty::Name { name, args: self.atoms()?, pos });
        }
        match self.atom()? {
            Some(ty) => Ok(ty),
            None => self.fail("a type"),
        }
    }

    /// The atoms at this place: the arguments of a name, the payload of a tag.
    fn atoms(&mut self) -> Result<Vec<Ty>, Fail> {
        let mut atoms = vec![];
        while let Some(atom) = self.atom()? {
            atoms.push(atom);
        }
        Ok(atoms)
    }

    /// An atom, if one starts here.
    fn atom(&mut self) -> Result<Option<Ty>, Fail> {
        let pos = self.at;
        if let Some(name) = self.upper()? {
            return Ok(Some(Ty::Name { name, args: vec![], pos }));
        }
        let closed = self.eat_keyword("closed")?;
        if !closed && let Some(name) = self.param()? {
            if name == "_" {
                let reason =
                    "types are open by default, so there is no _: write < > for any tag, or use a type parameter";
                return Err((pos, Code::UnderscoreType, reason.into()));
            }
            return Ok(Some(Ty::Param { name, pos }));
        }
        match self.rest().as_bytes().first() {
            Some(b'(') if !closed => self.nested(Parser::parenthesized).map(Some),
            Some(b'{') => self.nested(|p| p.record(closed)).map(Some),
            Some(b'<') => self.nested(|p| p.variant(closed)).map(Some),
            _ if closed => self.fail("'{' or '<' after closed"),
            _ => Ok(None),
        }
    }

    /// `part`, a level deeper, after the bracket that opens it.
    fn nested(&mut self, part: impl FnOnce(&mut Self) -> Result<Ty, Fail>) -> Result<Ty, Fail> {
        if self.depth == MAX_TYPE_NESTING {
            let reason = format!("types nested deeper than {MAX_TYPE_NESTING} levels");
            return Err((self.at, Code::TypeTooDeep, reason));
        }
        self.depth += 1;
        let ty = part(self)?;
        self.depth -= 1;
        Ok(ty)
    }

    fn parenthesized(&mut self) -> Result<Ty, Fail> {
        self.skip(1)?;
        let ty = self.ty()?;
        self.sym(")")?;
        Ok(ty)
    }

    fn record(&mut self, closed: bool) -> Result<Ty, Fail> {
        let pos = self.at;
        self.skip(1)?;
        let (mut fields, mut spreads) = (vec![], vec![]);
        loop {
            let attrs = self.attributes()?;
            if self.starts_with("...") {
                spreads.push(self.spread(&attrs, fields.len())?);
            } else {
                let pos = self.at;
                let Some(key) = self.key()? else {
                    if !attrs.is_empty() {
                        return self.fail("a field after the attributes");
                    }
                    break;
                };
                let optional = self.eat("?")?;
                self.sym(":")?;
                fields.push(Field { key, optional, ty: self.ty()?, pos, attrs });
            }
            // A trailing comma only after a member: `{,}` is not a record (grammar: record_type).
            if !self.eat(",")? {
                break;
            }
        }
        self.sym("}")?;
        Ok(Ty::Record { closed, fields, spreads, pos })
    }

    /// A field's key, if one is here: a word, or a string with the escapes of data strings.
    fn key(&mut self) -> Result<Option<String>, Fail> {
        if !self.starts_with("\"") {
            return self.lower();
        }
        let (key, end) = string(self.text, self.at)?;
        self.at = end;
        self.skip(0)?;
        Ok(Some(key))
    }

    fn variant(&mut self, closed: bool) -> Result<Ty, Fail> {
        let pos = self.at;
        self.skip(1)?;
        let (mut cases, mut spreads) = (vec![], vec![]);
        // Where the last `|` is: a case follows each, also the one before the first case.
        let start = self.at;
        let mut bar = self.eat("|")?.then_some(start);
        loop {
            let attrs = self.attributes()?;
            let pos = self.at;
            if self.starts_with("...") {
                spreads.push(self.spread(&attrs, cases.len())?);
            } else if let Some(tag) = self.upper()? {
                cases.push(Case { tag, payload: self.atoms()?, positional: false, pos, attrs });
            } else if !attrs.is_empty() {
                return self.fail("a tag after the attributes");
            } else {
                self.at = bar.unwrap_or(self.at);
                break;
            }
            bar = Some(self.at);
            if !self.eat("|")? {
                break;
            }
        }
        self.sym(">")?;
        Ok(Ty::Variant { closed, cases, spreads, pos })
    }

    /// `...Name`, after `at` entries of its own, without `attrs`. One token
    /// (spec §14): no whitespace, line break or comment between `...` and the name, `schema-syntax` after `...`.
    fn spread(&mut self, attrs: &[Attribute], at: usize) -> Result<Spread, Fail> {
        if let Some(a) = attrs.first() {
            let reason = "a spread can't have attributes: the fields or tags it copies keep their own";
            return Err((a.pos, Code::AttributeOnSpread, reason.into()));
        }
        self.at += "...".len();
        let pos = self.at;
        match self.word(|b| !b.is_ascii_digit())? {
            Some(name) if name.starts_with(|c: char| c.is_ascii_uppercase()) => Ok(Spread { name, at, pos }),
            Some(name) => {
                let name = quote(&name);
                let reason =
                    format!("row parameters (...{name}) aren't supported; spread a named type instead: ...UserEvent");
                Err((pos, Code::RowParameter, reason))
            }
            None => self.fail(SPREAD_ONE_WORD),
        }
    }
}

/// The error of attribute arguments whose `(` at `open` has no `)`: what
/// reading them value by value finds first, as for any arguments. A value
/// that isn't one is the data parser's error; after the last value, a comma
/// or nothing means the `(` is unclosed, anything else that a `,` or `)` is
/// missing.
fn unclosed_arguments(text: &str, attribute: &str, open: usize) -> Fail {
    let inner = &text[open + 1..];
    match arguments(inner) {
        Err(e) => (open + e.offset, e.code, format!("in the arguments of @{}: {}", quote(attribute), e.reason)),
        Ok(values) if values.is_empty() || inner.trim_end().ends_with(',') => {
            (open, Code::UnclosedBracket, format!("unclosed '(' of @{}", quote(attribute)))
        }
        Ok(_) => {
            (text.len(), Code::MissingComma, format!("expected ',' or ')' in the arguments of @{}", quote(attribute)))
        }
    }
}

/// The values of attribute arguments: `inner`, the text after their `(`.
/// They don't start the file, so a byte order mark at their start is a
/// mistake, as after a comma, and `#haus` no version directive. They are
/// parsed after a space that stands for the `(`: an error's offset is from
/// the `(`.
fn arguments(inner: &str) -> Result<Vec<Value>, haus::SyntaxError> {
    haus::parse(&format!(" {inner}"))
}

/// Whether `module` is a path (grammar `path`): `./` or one or more `../`,
/// then names, each starting with `[A-Za-z0-9_-]` and made of
/// `[A-Za-z0-9_.-]` with no `.` at its end, separated by single `/`s.
pub fn is_path(module: &str) -> bool {
    let names = match module.strip_prefix("./") {
        Some(rest) => Some(rest),
        None => {
            let mut rest = module.strip_prefix("../");
            while let Some(up) = rest.and_then(|r| r.strip_prefix("../")) {
                rest = Some(up);
            }
            rest
        }
    };
    names.is_some_and(|names| names.split('/').all(is_path_name))
}

/// Whether `name` is a name of a path (grammar `path_name`): `[A-Za-z0-9_.-]`,
/// with no `.` at its start or end (Windows drops one at the end of a file's name).
pub(crate) fn is_path_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('.')
        && !name.ends_with('.')
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b))
}

/// The `//` lines at the end of `above`, the text above a line (no blank line in between).
fn doc_comment(above: &str) -> String {
    let lines: Vec<&str> = above
        .lines()
        .rev()
        .map_while(|l| l.trim().strip_prefix("//").map(|l| l.strip_prefix(' ').unwrap_or(l)))
        .collect();
    lines.into_iter().rev().collect::<Vec<_>>().join("\n")
}

// ── checks ───────────────────────────────────────────────────

/// What the grammar allows but the spec doesn't (§14): types defined twice
/// or named like a prelude type, duplicate fields and tags, `closed < >`,
/// row parameters (`...r`), and attributes with arguments they don't take,
/// twice on one thing, or on a spread. Returns the warnings, unknown
/// attributes: the first [`MAX_WARNINGS`] in source order, and how many more there are.
fn check(file: &File) -> Result<(Vec<Fail>, usize), Fail> {
    fn first_duplicate<'a>(mut names: impl Iterator<Item = (&'a str, usize)>) -> Option<(&'a str, usize)> {
        let mut seen = HashSet::new();
        names.find(|(n, _)| !seen.insert(*n))
    }
    let types = file.types.iter().map(|d| (d.name.as_str(), d.pos));
    if let Some((name, pos)) = first_duplicate(types) {
        return Err((pos, Code::DuplicateType, format!("{} is defined twice", quote(name))));
    }
    if let Some(d) = file.types.iter().find(|d| PRELUDE.iter().any(|(n, _)| *n == d.name)) {
        return Err((
            d.pos,
            Code::RedefinePrelude,
            format!("{} is a prelude type and can't be redefined", quote(&d.name)),
        ));
    }
    if let Some(imp) = file.imports.iter().find(|imp| imp.names.is_empty()) {
        let module = quote_module(&imp.module);
        let reason = format!("import {module} names no type: import {module} (Name, …)");
        return Err((imp.pos, Code::UnknownImport, reason));
    }
    if let Some((imp, reason)) = file.imports.iter().find_map(|imp| Some((imp, import_version(&imp.module)?))) {
        return Err((imp.pos, Code::ImportVersion, reason));
    }
    if let Some(imp) =
        file.imports.iter().find(|imp| imp.module.starts_with('@') && !is_package_name(package(&imp.module)))
    {
        let reason = format!(
            "unknown module {}: a package is @org/name, in lowercase letters, digits, -, . and _",
            quote_module(&imp.module)
        );
        return Err((imp.pos, Code::UnknownModule, reason));
    }
    for d in &file.types {
        let mut seen = HashSet::new();
        for p in &d.params {
            if p.starts_with('_') {
                let reason =
                    format!("{} can't be a parameter name: a parameter starts with a lowercase letter", quote(p));
                return Err((d.pos, Code::InvalidParameter, reason));
            }
            if !seen.insert(p) {
                return Err((d.pos, Code::InvalidParameter, format!("parameter {} appears twice", quote(p))));
            }
        }
    }
    fn ty(t: &Ty) -> Result<(), Fail> {
        match t {
            Ty::Name { args, .. } => args.iter().try_for_each(ty),
            Ty::Param { .. } => Ok(()),
            Ty::Record { fields, .. } => match first_duplicate(fields.iter().map(|f| (f.key.as_str(), f.pos))) {
                Some((key, pos)) => Err((pos, Code::DuplicateField, format!("duplicate field {}", quote(key)))),
                None => fields.iter().try_for_each(|f| ty(&f.ty)),
            },
            Ty::Variant { closed: true, cases, spreads, pos } if cases.is_empty() && spreads.is_empty() => {
                Err((*pos, Code::ClosedEmptyVariant, "a closed variant needs at least one tag".into()))
            }
            Ty::Variant { cases, .. } => match first_duplicate(cases.iter().map(|c| (c.tag.as_str(), c.pos))) {
                Some((tag, pos)) => Err((pos, Code::DuplicateTag, format!("duplicate tag {}", quote(tag)))),
                None => cases.iter().flat_map(|c| &c.payload).try_for_each(ty),
            },
        }
    }
    file.types.iter().try_for_each(|d| ty(&d.ty))?;
    let (mut warnings, mut left_out) = (vec![], 0);
    for a in attribute_lists(file).into_iter().map(attributes) {
        for a in a? {
            // One that isn't reported is counted, and nothing made for it.
            if warnings.len() == MAX_WARNINGS {
                left_out += 1;
                continue;
            }
            let reason = format!("unknown attribute @{}: this version of haus ignores it", quote(&a.name));
            warnings.push((a.pos, Code::UnknownAttribute, reason));
        }
    }
    Ok((warnings, left_out))
}

/// Every list of attributes in a file: of its types, fields and tags.
fn attribute_lists(file: &File) -> Vec<&[Attribute]> {
    fn ty<'a>(t: &'a Ty, out: &mut Vec<&'a [Attribute]>) {
        match t {
            Ty::Name { args, .. } => args.iter().for_each(|a| ty(a, out)),
            Ty::Param { .. } => {}
            Ty::Record { fields, .. } => fields.iter().for_each(|f| {
                out.push(&f.attrs);
                ty(&f.ty, out);
            }),
            Ty::Variant { cases, .. } => cases.iter().for_each(|c| {
                out.push(&c.attrs);
                c.payload.iter().for_each(|p| ty(p, out));
            }),
        }
    }
    let mut out = vec![];
    for d in &file.types {
        out.push(d.attrs.as_slice());
        ty(&d.ty, &mut out);
    }
    out
}

/// The attributes of one type, field or tag: defined ones with the right
/// arguments, once each. Unknown ones, which this returns, are accepted with
/// a warning: they may come from a later version of haus (spec §14).
fn attributes(attrs: &[Attribute]) -> Result<Vec<&Attribute>, Fail> {
    let mut unknown = vec![];
    for (i, a) in attrs.iter().enumerate() {
        let args = a.args.as_ref().map_err(Clone::clone)?;
        if !DEFINED_ATTRIBUTES.contains(&a.name.as_str()) {
            unknown.push(a);
            continue;
        }
        if attrs[..i].iter().any(|b| b.name == a.name) {
            return Err((a.pos, Code::AttributeTwice, format!("@{} is written twice here", a.name)));
        }
        if a.name == "deprecated" && !matches!(args.as_slice(), [] | [Value::String(_)]) {
            let reason = "@deprecated takes at most one argument, a string: @deprecated(\"use email\")";
            return Err((a.pos, Code::AttributeArguments, reason.into()));
        }
        // Messages show it whole, like the texts of rules (rules.md §4.1).
        if let [Value::String(text)] = args.as_slice() {
            let why = unshowable(text).or(is_long(text).then(|| format!("has more than {MAX_TEXT} characters")));
            if let Some(why) = why {
                return Err((a.pos, Code::AttributeArguments, format!("the text of @{} {why}", a.name)));
            }
        }
    }
    Ok(unknown)
}

/// What is wrong, at a byte offset, and its code.
pub type Fail = (usize, Code, String);

/// Names of the rule language's definitions as names of captures,
/// parameters or binders (spec/rules.md §3.1): checked once the file is read.
fn definition_names(file: &File) -> Result<(), Fail> {
    rules::name_clash(&file.rules).map_or(Ok(()), Err)
}
