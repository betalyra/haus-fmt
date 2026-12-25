use crate::json::escape;
use std::error::Error as StdError;
use std::fmt::{self, Write as _};
use std::sync::Arc;

pub use crate::error_codes::{ErrorCategory, ErrorCode};

impl ErrorCode {
    /// The code called `name` (`payload-newline`), if the catalogue has it.
    pub fn from_name(name: &str) -> Option<ErrorCode> {
        ErrorCode::ALL.into_iter().find(|c| c.as_str() == name)
    }

    /// Its documentation: `https://haus-fmt.org/docs/errors#<code>`.
    pub fn docs(self) -> String {
        format!("https://haus-fmt.org/docs/errors#{}", self.as_str())
    }
}

/// `payload-newline`.
impl fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A syntax error, with its position (spec §8) and its code (spec §17).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyntaxError {
    /// Which mistake it is.
    pub code: ErrorCode,
    /// The message, without position.
    pub reason: String,
    /// Byte offset in the input.
    pub offset: usize,
    /// 1-based line.
    pub line: usize,
    /// 1-based column, in Unicode code points.
    pub column: usize,
    details: Details,
}

/// What an error says beyond its message (spec §17), boxed: errors pass
/// through recursive code, whose frames stay small this way.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct Details(Option<Box<Extra>>);

#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct Extra {
    expected: Option<String>,
    found: Option<String>,
    hint: Option<String>,
    rejected: Option<Rejected>,
}

/// What a codec rejected a value with (spec §13.4): the application's own error.
type Cause = Arc<dyn StdError + Send + Sync + 'static>;

/// Who rejected a value its type's schema accepts: [`Rejection`], owned.
#[derive(Debug, Clone)]
enum Rejected {
    Rule { type_id: String },
    Codec { type_id: String, cause: Cause },
}

/// Two codecs' rejections are the same if their types and their causes'
/// messages are: a cause is the application's value, which needn't compare.
impl PartialEq for Rejected {
    fn eq(&self, other: &Rejected) -> bool {
        match (self, other) {
            (Rejected::Rule { type_id: a }, Rejected::Rule { type_id: b }) => a == b,
            (Rejected::Codec { type_id: a, cause: c }, Rejected::Codec { type_id: b, cause: d }) => {
                a == b && c.to_string() == d.to_string()
            }
            _ => false,
        }
    }
}

impl Eq for Rejected {}

/// Who rejected a value its type's schema accepts (spec §13.4, rules.md
/// §9.5): the type's rule (`rule-rejected`) or the application's codec
/// (`codec-rejected`). [`DecodeError::rejection`] gives it.
///
/// ```
/// use haus::{DecodeError, Rejection};
///
/// let e = DecodeError::rule_rejected("@haus-fmt/money@1#Currency", "not three capital letters");
/// assert!(matches!(e.rejection(), Some(Rejection::Rule { .. })));
/// assert_eq!(e.rejection().map(|r| r.type_id()), Some("@haus-fmt/money@1#Currency"));
/// ```
#[derive(Debug, Clone, Copy)]
pub enum Rejection<'a> {
    /// `rule-rejected`: the rule of the type `type_id`
    /// (`@haus-fmt/money@1#Currency`) rejects the value.
    Rule { type_id: &'a str },
    /// `codec-rejected`: the application's codec for the type `type_id`
    /// rejects the value, with `cause`, the error the codec failed with.
    /// [`std::error::Error::source`] gives the cause too: downcast it to the
    /// codec's error type.
    Codec { type_id: &'a str, cause: &'a (dyn StdError + Send + Sync + 'static) },
}

impl<'a> Rejection<'a> {
    /// The id of the type whose rule or codec rejected the value.
    pub fn type_id(self) -> &'a str {
        match self {
            Rejection::Rule { type_id, .. } | Rejection::Codec { type_id, .. } => type_id,
        }
    }
}

impl Details {
    fn extra(&self) -> Option<&Extra> {
        self.0.as_deref()
    }
    fn with(self, f: impl FnOnce(&mut Extra)) -> Details {
        let mut extra = self.0.unwrap_or_default();
        f(&mut extra);
        Details(Some(extra))
    }
    fn expected(&self) -> Option<&str> {
        self.extra().and_then(|e| e.expected.as_deref())
    }
    fn found(&self) -> Option<&str> {
        self.extra().and_then(|e| e.found.as_deref())
    }
    fn hint(&self) -> Option<&str> {
        self.extra().and_then(|e| e.hint.as_deref())
    }
    fn rejected(&self) -> Option<&Rejected> {
        self.extra().and_then(|e| e.rejected.as_ref())
    }
}

/// The accessors and builders every error type has: [`SyntaxError`],
/// [`DecodeError`], [`EncodeError`].
macro_rules! details {
    ($t:ty) => {
        impl $t {
            /// What should be there, where that is natural: `','`, `Int64`.
            pub fn expected(&self) -> Option<&str> {
                self.details.expected()
            }

            /// What is there instead: `'{'`, `2.5`.
            pub fn found(&self) -> Option<&str> {
                self.details.found()
            }

            /// A concrete fix: the one for this case, or the catalogue's for the code.
            pub fn hint(&self) -> &str {
                self.details.hint().unwrap_or(self.code.hint())
            }

            /// The documentation of the code: `https://haus-fmt.org/docs/errors#<code>`.
            pub fn docs(&self) -> String {
                self.code.docs()
            }

            /// With what should be there, and what is.
            pub fn with_expected_found(self, expected: impl Into<String>, found: impl Into<String>) -> Self {
                let details = self.details.with(|e| {
                    e.expected = Some(expected.into());
                    e.found = Some(found.into());
                });
                Self { details, ..self }
            }

            /// With what should be there.
            pub fn with_expected(self, expected: impl Into<String>) -> Self {
                Self { details: self.details.with(|e| e.expected = Some(expected.into())), ..self }
            }

            /// With a fix for this case, better than the code's.
            pub fn with_hint(self, hint: impl Into<String>) -> Self {
                Self { details: self.details.with(|e| e.hint = Some(hint.into())), ..self }
            }
        }
    };
}
details!(SyntaxError);
details!(DecodeError);
details!(EncodeError);

impl fmt::Display for SyntaxError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} at {}:{}", self.reason, self.line, self.column)
    }
}

impl std::error::Error for SyntaxError {}

impl SyntaxError {
    /// An error at byte offset `at` of `src`.
    pub(crate) fn at(src: &str, at: usize, code: ErrorCode, reason: impl Into<String>) -> SyntaxError {
        let at = Position::START.after(&src[..floor_char_boundary(src, at.min(src.len()))]);
        SyntaxError::new(code, reason, at)
    }

    pub(crate) fn new(code: ErrorCode, reason: impl Into<String>, at: Position) -> SyntaxError {
        SyntaxError {
            code,
            reason: reason.into(),
            offset: at.offset,
            line: at.line,
            column: at.column,
            details: Details::default(),
        }
    }

    /// The same error, at its place, with nothing of the text in its message,
    /// what was found or its hint: for a text that may hold a secret where
    /// the error is (spec §15, "Secrets").
    ///
    /// ```
    /// let e = haus::parse("{ password: hunter2 }").unwrap_err().without_text();
    /// assert_eq!(e.reason, "bare identifier (the text is not shown: it may hold a Secret)");
    /// assert_eq!((e.code, e.column, e.found()), (haus::ErrorCode::BareIdentifier, 13, None));
    /// ```
    pub fn without_text(self) -> SyntaxError {
        let reason = format!(
            "{} (the text is not shown: it may hold a Secret)",
            self.code.as_str().replace('-', " ").replace("utf8", "UTF-8")
        );
        // What was expected is of the grammar, never of the text.
        let expected = self.expected().map(str::to_owned);
        let e = SyntaxError { reason, details: Details::default(), ..self };
        match expected {
            Some(expected) => e.with_expected(expected),
            None => e,
        }
    }

    /// The same error, in a piece of text that starts at `origin` of the whole input.
    pub(crate) fn from(self, origin: Position) -> SyntaxError {
        SyntaxError {
            offset: origin.offset + self.offset,
            column: if self.line == 1 { origin.column + self.column - 1 } else { self.column },
            line: origin.line + self.line - 1,
            ..self
        }
    }

    /// The JSON form of spec §17: `{ code, message, line, column, expected?, found?, hint, docs }`.
    pub fn to_json(&self) -> String {
        json_form(&ErrorJson {
            code: self.code,
            message: &self.reason,
            position: Some((self.line, self.column)),
            path: None,
            expected: self.expected(),
            found: self.found(),
            hint: self.hint(),
            type_id: None,
        })
    }
}

/// The members of an error's JSON form (spec §17); those that are None are left out.
/// [`ErrorJson::write`] writes it.
#[derive(Debug, Clone, Copy)]
pub struct ErrorJson<'a> {
    pub code: ErrorCode,
    pub message: &'a str,
    /// Line and column, for an error in text.
    pub position: Option<(usize, usize)>,
    /// The place in the value (`$.items[2].price`), for an error in a value:
    /// its keys whole ([`crate::whole_path_step`]) in the one error of a
    /// decode or an encode, cut ([`crate::path_step`]) in the issues of a check.
    pub path: Option<&'a str>,
    pub expected: Option<&'a str>,
    pub found: Option<&'a str>,
    pub hint: &'a str,
    /// The member `type`: the id of the type whose codec or rule rejected
    /// the value, in `codec-rejected` and `rule-rejected`.
    pub type_id: Option<&'a str>,
}

impl ErrorJson<'_> {
    /// The JSON text, on one line:
    /// `{"code":…,"message":…,"line":…,"column":…,"path":…,"expected":…,"found":…,"hint":…,"type":…,"docs":…}`,
    /// without the members that are None. Other crates' errors (schema files,
    /// checkers) use it to give the same form.
    pub fn write(&self) -> String {
        json_form(self)
    }
}

fn json_form(e: &ErrorJson) -> String {
    let mut out = String::from("{");
    let mut member = |name: &str, value: &str, quoted: bool| {
        if out.len() > 1 {
            out.push(',');
        }
        let Ok(()) = escape(name, &mut out);
        out.push(':');
        match quoted {
            true => {
                let Ok(()) = escape(value, &mut out);
            }
            false => out.push_str(value),
        }
    };
    member("code", e.code.as_str(), true);
    member("message", e.message, true);
    if let Some((line, column)) = e.position {
        member("line", &line.to_string(), false);
        member("column", &column.to_string(), false);
    }
    if let Some(path) = e.path {
        member("path", path, true);
    }
    if let Some(expected) = e.expected {
        member("expected", expected, true);
    }
    if let Some(found) = e.found {
        member("found", found, true);
    }
    member("hint", e.hint, true);
    if let Some(type_id) = e.type_id {
        member("type", type_id, true);
    }
    member("docs", &e.code.docs(), true);
    out.push('}');
    out
}

/// A place in the input: byte offset, 1-based line and column (in code points).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Position {
    pub offset: usize,
    pub line: usize,
    pub column: usize,
}

impl Position {
    pub const START: Position = Position { offset: 0, line: 1, column: 1 };
    /// After a byte order mark, which is column 1, as in the whole-text parser.
    pub const AFTER_BOM: Position = Position { offset: 3, line: 1, column: 2 };

    /// Where the input is after `text`, starting here.
    pub fn after(self, text: &str) -> Position {
        /// A text this short, as most items of a stream are, is read once
        /// sooner than searched.
        const SHORT: usize = 64;
        let offset = self.offset + text.len();
        if text.len() <= SHORT {
            let (line, column) = text.bytes().fold((self.line, self.column), |(line, column), b| match b {
                b'\n' => (line + 1, 1),
                // The bytes of a character after its first count nothing.
                b => (line, column + usize::from(b & 0xC0 != 0x80)),
            });
            return Position { offset, line, column };
        }
        match text.rfind('\n') {
            None => Position { offset, column: self.column + text.chars().count(), ..self },
            Some(at) => {
                let breaks = text.as_bytes()[..=at].iter().filter(|&&b| b == b'\n').count();
                Position { offset, line: self.line + breaks, column: 1 + text[at + 1..].chars().count() }
            }
        }
    }
}

fn floor_char_boundary(s: &str, mut i: usize) -> usize {
    while !s.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// A value that doesn't match its type, with where it is: `.total(Money)[1]: …`,
/// and its code (spec §17).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodeError {
    /// Which mistake it is.
    pub code: ErrorCode,
    /// Where in the value, outermost first; empty at the root.
    pub path: Vec<Segment>,
    pub reason: String,
    details: Details,
}

/// One step into a value.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Segment {
    /// A record field: `.name`, or `["pt-BR"]` for keys that aren't identifiers.
    Field(String),
    /// An array item or a payload value: `[2]`.
    Index(usize),
    /// The payload of a tag: `(Money)`.
    Tag(String),
}

impl DecodeError {
    pub fn new(code: ErrorCode, reason: impl Into<String>) -> DecodeError {
        DecodeError { code, path: Vec::new(), reason: reason.into(), details: Details::default() }
    }

    /// `rule-rejected` (rules.md §9.5): the rule of the type `type_id`
    /// rejects a value its shape accepts, with `message`, the failure's
    /// message.
    pub fn rule_rejected(type_id: impl Into<String>, message: impl Into<String>) -> DecodeError {
        let rejected = Rejected::Rule { type_id: type_id.into() };
        DecodeError::new(ErrorCode::RuleRejected, message).rejected_by(rejected)
    }

    /// `codec-rejected` (spec §13.4): the application's codec for the type
    /// `type_id` rejects a value its schema accepts, with `cause`, which the
    /// error keeps ([`DecodeError::rejection`], [`std::error::Error::source`])
    /// and whose message is the error's.
    pub fn codec_rejected(
        type_id: impl Into<String>,
        cause: impl Into<Box<dyn StdError + Send + Sync>>,
    ) -> DecodeError {
        let cause: Cause = Arc::from(cause.into());
        let reason = cause.to_string();
        DecodeError::new(ErrorCode::CodecRejected, reason)
            .rejected_by(Rejected::Codec { type_id: type_id.into(), cause })
    }

    fn rejected_by(self, rejected: Rejected) -> DecodeError {
        DecodeError { details: self.details.with(|e| e.rejected = Some(rejected)), ..self }
    }

    /// Who rejected the value, for `rule-rejected` (the rule of which type)
    /// and `codec-rejected` (the application's codec, and what it failed
    /// with); None for every other error.
    pub fn rejection(&self) -> Option<Rejection<'_>> {
        match (self.code, self.details.rejected()?) {
            (ErrorCode::RuleRejected, Rejected::Rule { type_id }) => Some(Rejection::Rule { type_id }),
            (ErrorCode::CodecRejected, Rejected::Codec { type_id, cause }) => {
                Some(Rejection::Codec { type_id, cause: cause.as_ref() })
            }
            _ => None,
        }
    }

    /// The same error with another code: the same problem, which is another mistake here.
    pub fn with_code(self, code: ErrorCode) -> DecodeError {
        DecodeError { code, ..self }
    }

    /// The same error, one step further out. Errors are built from the
    /// inside out, so this prepends.
    fn within(mut self, segment: Segment) -> DecodeError {
        self.path.insert(0, segment);
        self
    }

    /// The same error, inside field `key`.
    pub fn field(self, key: &str) -> DecodeError {
        self.within(Segment::Field(key.to_owned()))
    }

    /// The same error, inside item `i` of an array or a payload.
    pub fn index(self, i: usize) -> DecodeError {
        self.within(Segment::Index(i))
    }

    /// The same error, inside the payload of `tag`.
    pub fn tag(self, tag: &str) -> DecodeError {
        self.within(Segment::Tag(tag.to_owned()))
    }

    /// The place in the value as spec §15 writes it: `$.items[2].price`.
    /// Tags are left out: the arguments of a payload are `[i]`, the fields of a record payload `.name`.
    pub fn place(&self) -> String {
        place(&self.path)
    }

    /// The same with every key whole, however long, as the member `path` of
    /// the JSON form has it (spec §17): for programs, which find the value by it.
    pub fn whole_place(&self) -> String {
        whole_place(&self.path)
    }

    /// The JSON form of spec §17: `{ code, message, path, expected?, found?,
    /// hint, type?, docs }`. A codec's cause is no member: the message
    /// is its.
    pub fn to_json(&self) -> String {
        let rejection = self.rejection();
        json_form(&ErrorJson {
            code: self.code,
            message: &self.reason,
            position: None,
            path: Some(&self.whole_place()),
            expected: self.expected(),
            found: self.found(),
            hint: self.hint(),
            type_id: rejection.map(Rejection::type_id),
        })
    }
}

/// `$.items[2].price`, the place of spec §15.
pub(crate) fn place(path: &[Segment]) -> String {
    let steps = path.iter().filter(|s| !matches!(s, Segment::Tag(_)));
    steps.fold(String::from("$"), |mut out, s| {
        let _ = write!(out, "{s}");
        out
    })
}

/// [`place`] with every key whole.
fn whole_place(path: &[Segment]) -> String {
    path.iter().fold(String::from("$"), |out, s| match s {
        Segment::Field(key) => out + &whole_path_step(key),
        Segment::Index(i) => out + &format!("[{i}]"),
        Segment::Tag(_) => out,
    })
}

/// [`path_step`] with the key whole, however long it is, as the member
/// `path` of the error of a decode or an encode has it (spec §17).
///
/// ```
/// assert_eq!(haus::whole_path_step(&"k".repeat(41)), format!(".{}", "k".repeat(41)));
/// assert_eq!(haus::whole_path_step("pt-BR"), r#"["pt-BR"]"#);
/// ```
pub fn whole_path_step(key: &str) -> String {
    if is_identifier(key) {
        return format!(".{key}");
    }
    let mut out = String::from("[");
    let Ok(()) = crate::ser::quote(key, &mut out);
    out + "]"
}

/// A key that a message names: `price`, `"pt-BR"`, cut as in [`path_step`].
pub(crate) fn shown_key(key: &str) -> String {
    match is_identifier(key) {
        true => crate::scan::shown(key),
        false => format!("\"{}\"", crate::scan::shown_quoted(key).0),
    }
}

/// A key as a step of a path (spec §15): `.price` for an identifier, else
/// as a canonical haus string (spec §12), `["pt-BR"]`. A key longer than 40
/// characters as shown is cut, marked with `…` (§9, item 2):
/// `["pneumonoultramicroscopicsilicovolcanoco…"]`.
///
/// ```
/// assert_eq!(haus::path_step("price"), ".price");
/// assert_eq!(haus::path_step("pt-BR"), r#"["pt-BR"]"#);
/// assert_eq!(haus::path_step(&"k".repeat(41)), format!(r#"["{}…"]"#, "k".repeat(39)));
/// ```
pub fn path_step(key: &str) -> String {
    let (quoted, cut) = crate::scan::shown_quoted(key);
    match !cut && is_identifier(key) {
        true => format!(".{key}"),
        false => format!("[\"{quoted}\"]"),
    }
}

impl fmt::Display for Segment {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Segment::Field(key) => f.write_str(&path_step(key)),
            Segment::Index(i) => write!(f, "[{i}]"),
            Segment::Tag(tag) => write!(f, "({})", crate::scan::shown(tag)),
        }
    }
}

/// A key written without quotes: `name`, `_id`.
fn is_identifier(key: &str) -> bool {
    key.starts_with(|c: char| c.is_ascii_lowercase() || c == '_')
        && key.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_')
}

/// `path: reason`, or just the reason at the root.
fn at_path(path: &[Segment], reason: &str, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    path.iter().try_for_each(|s| fmt::Display::fmt(s, f))?;
    if path.is_empty() { f.write_str(reason) } else { write!(f, ": {reason}") }
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        at_path(&self.path, &self.reason, f)
    }
}

/// The source of a `codec-rejected` is its cause, the error the application's
/// codec failed with (spec §13.4): `e.source()?.downcast_ref::<MyError>()`.
impl StdError for DecodeError {
    fn source(&self) -> Option<&(dyn StdError + 'static)> {
        match self.rejection()? {
            Rejection::Codec { cause, .. } => Some(cause),
            Rejection::Rule { .. } => None,
        }
    }
}

/// A Rust value that can't be encoded, with where it is: `.data[3]: number
/// literal longer than 100 characters`, and its code (spec §17): one beyond
/// the encoder's limits (spec §7, §9.8), a secret encoded without
/// [`Encoder::reveal_secrets`](crate::Encoder::reveal_secrets)
/// (`cannot-encode`, spec §15), a value a type's rule rejects
/// (`cannot-encode`), or a native value that has no haus form (a tag or
/// number given as text that isn't one, a record payload with a reserved
/// JSON key). Writing a [`Value`](crate::Value) never fails (spec §11).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodeError {
    /// Which mistake it is.
    pub code: ErrorCode,
    /// Where in the value, outermost first; empty at the root.
    pub path: Vec<Segment>,
    pub reason: String,
    details: Details,
}

impl EncodeError {
    pub fn new(code: ErrorCode, reason: impl Into<String>) -> EncodeError {
        EncodeError { code, path: Vec::new(), reason: reason.into(), details: Details::default() }
    }

    /// The same error, one step further out (errors are built from the
    /// inside out). `text-too-long` stays at the value given to the encoder,
    /// not a place in it (spec §15).
    pub fn within(mut self, segment: Segment) -> EncodeError {
        if self.code != ErrorCode::TextTooLong {
            self.path.insert(0, segment);
        }
        self
    }

    /// The same error, about value `i` of a stream or a file of several
    /// values: `$[i]`, followed by its place in the value. Every error
    /// says which value, `text-too-long` too.
    pub fn item(mut self, i: usize) -> EncodeError {
        self.path.insert(0, Segment::Index(i));
        self
    }

    /// The place in the value: `$.items[2].price` (see [`DecodeError::place`]).
    pub fn place(&self) -> String {
        place(&self.path)
    }

    /// The same with every key whole, however long, as the member `path` of
    /// the JSON form has it (spec §17): for programs, which find the value by it.
    pub fn whole_place(&self) -> String {
        whole_place(&self.path)
    }

    /// The JSON form of spec §17: `{ code, message, path, expected?, found?, hint, docs }`.
    pub fn to_json(&self) -> String {
        json_form(&ErrorJson {
            code: self.code,
            message: &self.reason,
            position: None,
            path: Some(&self.whole_place()),
            expected: self.expected(),
            found: self.found(),
            hint: self.hint(),
            type_id: None,
        })
    }

    /// The same mistake, found while reading (schema-based JSON read into a value that can't be written).
    pub(crate) fn into_decode(self) -> DecodeError {
        let EncodeError { code, path, reason, details } = self;
        DecodeError { code, path, reason, details }
    }
}

impl fmt::Display for EncodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        at_path(&self.path, &self.reason, f)
    }
}

impl std::error::Error for EncodeError {}

/// What isn't a haus value within the limits, rejected when a value is built
/// in code (spec §11, "Values built in code"), with its code (spec §17): a
/// number whose text isn't a number literal (`invalid-number`), a tag that
/// isn't a tag name (`invalid-tag`), a record with a key twice
/// (`duplicate-key`), and anything beyond the default limits of spec §7
/// (`number-too-long`, `exponent-too-large`, `nesting-too-deep`,
/// `text-too-long`). Values built so are haus
/// values: writing them, their canonical form, hash, equality and order
/// can't fail.
///
/// ```
/// use haus::{ErrorCode, Number, Record, Tag, Value};
/// assert_eq!(Number::new("01").unwrap_err().code, ErrorCode::InvalidNumber);
/// assert_eq!(Tag::new("lower").unwrap_err().code, ErrorCode::InvalidTag);
/// let mut r = Record::new();
/// r.insert("a", Value::from(1)).unwrap();
/// assert_eq!(r.insert("a", Value::from(2)).unwrap_err().to_string(), "duplicate key 'a'");
/// ```
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ValueError {
    /// Which mistake it is.
    pub code: ErrorCode,
    pub reason: String,
}

impl ValueError {
    pub(crate) fn new(code: ErrorCode, reason: impl Into<String>) -> ValueError {
        ValueError { code, reason: reason.into() }
    }

    /// The catalogue's fix for the code.
    pub fn hint(&self) -> &str {
        self.code.hint()
    }

    /// The documentation of the code: `https://haus-fmt.org/docs/errors#<code>`.
    pub fn docs(&self) -> String {
        self.code.docs()
    }

    /// The JSON form of spec §17: `{ code, message, hint, docs }`.
    pub fn to_json(&self) -> String {
        json_form(&ErrorJson {
            code: self.code,
            message: &self.reason,
            position: None,
            path: None,
            expected: None,
            found: None,
            hint: self.hint(),
            type_id: None,
        })
    }
}

impl fmt::Display for ValueError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.reason)
    }
}

impl std::error::Error for ValueError {}

/// The same mistake, in a value being encoded: at its root, until the
/// encoder adds where.
impl From<ValueError> for EncodeError {
    fn from(e: ValueError) -> Self {
        EncodeError::new(e.code, e.reason)
    }
}

/// The same mistake, in a value being decoded: at its root, until the
/// decoder adds where.
impl From<ValueError> for DecodeError {
    fn from(e: ValueError) -> Self {
        DecodeError::new(e.code, e.reason)
    }
}

/// Reading or writing a typed value: the input can't be read, isn't haus or
/// doesn't match its type, or a value can't be written.
#[derive(Debug)]
pub enum Error {
    Syntax(SyntaxError),
    Decode(DecodeError),
    Encode(EncodeError),
    Io(std::io::Error),
}

impl Error {
    /// The error's code (spec §17); None for an I/O error, which is not a mistake in the data.
    pub fn code(&self) -> Option<ErrorCode> {
        match self {
            Error::Syntax(e) => Some(e.code),
            Error::Decode(e) => Some(e.code),
            Error::Encode(e) => Some(e.code),
            Error::Io(_) => None,
        }
    }

    /// The JSON form of spec §17; None for an I/O error.
    pub fn to_json(&self) -> Option<String> {
        match self {
            Error::Syntax(e) => Some(e.to_json()),
            Error::Decode(e) => Some(e.to_json()),
            Error::Encode(e) => Some(e.to_json()),
            Error::Io(_) => None,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Syntax(e) => e.fmt(f),
            Error::Decode(e) => e.fmt(f),
            Error::Encode(e) => e.fmt(f),
            Error::Io(e) => e.fmt(f),
        }
    }
}

impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Error::Syntax(e) => Some(e),
            Error::Decode(e) => Some(e),
            Error::Encode(e) => Some(e),
            Error::Io(e) => Some(e),
        }
    }
}

impl From<ValueError> for Error {
    fn from(e: ValueError) -> Self {
        Error::Encode(e.into())
    }
}

impl From<EncodeError> for Error {
    fn from(e: EncodeError) -> Self {
        Error::Encode(e)
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Error::Io(e)
    }
}

impl From<SyntaxError> for Error {
    fn from(e: SyntaxError) -> Self {
        Error::Syntax(e)
    }
}
impl From<DecodeError> for Error {
    fn from(e: DecodeError) -> Self {
        Error::Decode(e)
    }
}
