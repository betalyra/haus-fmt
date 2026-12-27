//! Data checked against a schema at runtime (spec §15): decoding a
//! [`Value`] with a type, and the diagnostics of `haus check` and editors.
//!
//! One walk does both. Decoding stops at the first error and builds the
//! value an encoder writes back (the suite's `output`); checking goes on
//! after errors, reports up to [`MAX_ERRORS`] of them with their place in the
//! text, and adds hints: fields and tags an open type doesn't list ("not in
//! the schema", with a "did you mean"), and deprecated fields and tags that
//! the data uses (spec §14). Messages follow the TypeScript checker
//! (typescript/packages/haus/src/check.ts).
//!
//! Decoding is linear in the input whatever the schema (spec §15, "The cost
//! of decoding"): a named type is one step from what it stands for, a
//! variant's case and a record's field are one look-up, and nothing is done
//! for the fields a type lists that a value doesn't have, before an error
//! names one. The steps are counted, a rule's included, and one that takes
//! more than any schema can need ends with `step-budget` (§9.8). A problem
//! inside a `Secret` is reported as one error at the secret, with its type
//! and never its value, a key or a tag of it.

use crate::decoded::{Decoded, Hidden, hide};
use crate::locate::{Node, locate, positions};
use crate::resolve::{Schema, TypeRule, tags};
use crate::secrets::Visible;
use crate::types::{Builtin, Case, Deprecation, InstanceId, Payload, Record, Type, TypeId, Variant};
use haus::meter::{Input, characters};
use haus::stream::{Options as StreamOptions, Reader};
use haus::{Encode, EncodeError, Encoder, ErrorCode as Code, Limits, Number, SyntaxError, Tag, Value};
use std::cell::OnceCell;
use std::ops::Range;
use std::sync::Arc;
use std::{fmt, iter};

/// At most this many errors are reported for one check, a stream's every
/// item together (spec §14, "Every error"); hints don't count. The check
/// says when it stopped there ([`CheckReport::stopped`]).
pub const MAX_ERRORS: usize = 200;
/// At most this many hints are reported for one check, a stream's every
/// item together, counted apart from errors (spec §14,
/// schema.check.hints-cap): the others are counted
/// ([`CheckReport::hints_left_out`]), not reported, and never stop the check.
pub const MAX_HINTS: usize = 200;
/// "Did you mean" compares a name with at most this many (spec §9, item 2):
/// where the type lists more, nothing is suggested.
const MAX_SUGGESTIONS: usize = 100;

/// How to check ([`Schema::check_report`]).
#[derive(Debug, Clone, Copy, Default)]
pub struct CheckOptions {
    /// Stop at the first error (`haus check --first`), with the hints found
    /// before it. By default every error is reported (spec §14, "Every
    /// error"), up to [`MAX_ERRORS`] errors.
    pub first: bool,
    /// The parser's limits, also the depth limit and the limits raw values
    /// are checked against.
    pub limits: Limits,
}

/// How to encode ([`Schema::encode_with`]).
#[derive(Debug, Clone, Copy, Default)]
pub struct EncodeOptions {
    /// Write every secret in full (spec §15, `revealSecrets`). Off by
    /// default: a secret is refused with `cannot-encode`, so that it leaves
    /// the program only by the program's choice.
    pub reveal_secrets: bool,
    /// The limits the value is checked against, and the text limit the one
    /// written (`text-too-long`, spec §7.2).
    pub limits: Limits,
}

/// What a check found ([`Schema::check_report`]): the issues, as a set
/// (which issues is specified, their order is not, spec §14), and whether
/// it stopped at [`MAX_ERRORS`] with more to report.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CheckReport {
    pub issues: Vec<Issue>,
    /// The check stopped at [`MAX_ERRORS`] errors: there are more.
    pub stopped: bool,
    /// The hints found past [`MAX_HINTS`]: counted, not reported.
    pub hints_left_out: usize,
}

impl CheckReport {
    /// No errors: the data decodes with the type (hints don't count).
    pub fn ok(&self) -> bool {
        self.issues.iter().all(|i| i.severity == Severity::Hint)
    }
}

/// How bad an issue is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Severity {
    /// The data doesn't fit the schema.
    Error,
    /// Allowed, but maybe not meant: a field or tag an open type doesn't
    /// list (a typo?), or a deprecated one.
    Hint,
}

impl fmt::Display for Severity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Severity::Error => "error",
            Severity::Hint => "hint",
        })
    }
}

/// One step into a value.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum Segment {
    /// A record field or map key: `.price`, `["pt-BR"]`. The key is whole,
    /// and shared by the issues of one check.
    Field(Arc<str>),
    /// An array item, a payload value, or a value of a stream: `[2]`.
    Index(usize),
}

/// Line and column, 1-based; columns count code points (spec §8).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Position {
    pub line: usize,
    pub column: usize,
}

/// A problem with data, or a hint about it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Issue {
    pub severity: Severity,
    /// Which mistake it is (spec §17): `missing-field`, or for a hint
    /// `unlisted-field`, `unlisted-tag` or `deprecated`.
    pub code: Code,
    /// The message, without the place.
    pub message: String,
    /// Where in the value: field names, whole, and indexes, outermost first.
    pub path: Vec<Segment>,
    /// Byte offsets in the data text, end exclusive, when checked from text.
    pub span: Option<Range<usize>>,
    /// Where `span` starts.
    pub position: Option<Position>,
    visible: Visible,
    /// Whether it is the error that ended a decode or an encode, not one of
    /// the issues of a check.
    ends: bool,
    /// What few issues have (boxed: errors are returned by value, and stay
    /// small this way).
    more: Option<Box<More>>,
}

/// What an [`Issue`] has beyond its code, message and place.
#[derive(Debug, Clone, PartialEq, Eq)]
enum More {
    /// A fix for this case, better than the catalogue's for the code.
    Fix(String),
    /// The syntax or limit error of the text this issue is (spec §8): its
    /// place is its line and column, not a path, and it ended the check.
    Syntax(SyntaxError),
    /// The rule that rejected the value (`rule-rejected`, rules.md §9.5):
    /// the type's id.
    Rule { type_id: Arc<str> },
}

impl Issue {
    fn new(severity: Severity, code: Code, message: String, path: Vec<Segment>) -> Issue {
        Issue {
            severity,
            code,
            message,
            path,
            span: None,
            position: None,
            visible: Visible::Nothing,
            ends: false,
            more: None,
        }
    }

    fn with_syntax(self, e: SyntaxError) -> Issue {
        Issue { more: Some(Box::new(More::Syntax(e))), ..self }
    }

    /// The syntax or limit error of the text this issue is, if it is one:
    /// its place is its [`position`](Issue::position), not its path, and it
    /// ended the check (spec §14, "Every error").
    pub fn syntax(&self) -> Option<&SyntaxError> {
        match self.more.as_deref() {
            Some(More::Syntax(e)) => Some(e),
            _ => None,
        }
    }

    fn error((code, message): (Code, String)) -> Issue {
        Issue::new(Severity::Error, code, message, vec![])
    }

    /// The rule of which type rejected the value, for `rule-rejected`
    /// (rules.md §9.5). None for every other issue (a schema decodes with no
    /// codecs: no `codec-rejected`).
    pub fn rejection(&self) -> Option<haus::Rejection<'_>> {
        match (self.code, self.more.as_deref()) {
            (Code::RuleRejected, Some(More::Rule { type_id })) => Some(haus::Rejection::Rule { type_id }),
            _ => None,
        }
    }

    /// What may be shown of the line the issue is on.
    pub fn visible(&self) -> Visible {
        self.visible
    }

    /// A concrete fix: the one for this case (`Point takes 2 arguments …`),
    /// or the catalogue's for the code (spec §17).
    pub fn hint(&self) -> &str {
        match self.more.as_deref() {
            Some(More::Fix(fix)) => fix,
            _ => self.code.hint(),
        }
    }

    /// The documentation of the code: `https://haus-fmt.org/docs/errors#<code>`.
    pub fn docs(&self) -> String {
        self.code.docs()
    }

    /// The JSON form of spec §17: `{ code, message, line?, column?, path, hint, type?, docs }`.
    /// The keys in `path` are whole in the error of a decode or an encode,
    /// and cut in an issue of a check, of which there can be many (spec §14).
    pub fn to_json(&self) -> String {
        let path = if self.ends { self.whole_path_string() } else { self.path_string() };
        let rejection = self.rejection();
        haus::ErrorJson {
            code: self.code,
            message: &self.message,
            position: self.position.map(|p| (p.line, p.column)),
            path: Some(&path),
            expected: None,
            found: None,
            hint: self.hint(),
            type_id: rejection.map(haus::Rejection::type_id),
        }
        .write()
    }

    /// The path as `$.items[2].price` (spec §15): a key that isn't an
    /// identifier as a canonical haus string (spec §12), `$.m["pt-BR"]`, and
    /// one longer than 40 characters as shown cut, marked with `…` (§9, item
    /// 2). [`Issue::path`] has the keys whole.
    pub fn path_string(&self) -> String {
        self.path_with(haus::path_step)
    }

    /// The path with its keys whole, however long, for programs.
    pub fn whole_path_string(&self) -> String {
        self.path_with(haus::whole_path_step)
    }

    fn path_with(&self, step: fn(&str) -> String) -> String {
        self.path.iter().fold("$".to_owned(), |out, s| {
            out + &match s {
                Segment::Index(i) => format!("[{i}]"),
                Segment::Field(k) => step(k),
            }
        })
    }
}

/// `expected Int, found the string "7" at $.items[2].id`.
impl fmt::Display for Issue {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} at {}", self.message, self.path_string())
    }
}

impl std::error::Error for Issue {}

impl Schema {
    /// Decode `value` with the type `name` (a definition without parameters)
    /// as spec §15 says. The result is the value an encoder writes back:
    /// numbers in their written form (`0xFF` as `255`, `-0` as an integer
    /// `0`, floats in their one spelling), fields an open record ignores
    /// left out, and everything else as it was, with its secrets hidden
    /// ([`Decoded`]). Fails with the first error. For a `Stream`
    /// definition, `value` is one value of the stream.
    pub fn decode(&self, name: &str, value: &Value) -> Result<Decoded, Issue> {
        self.decode_with(name, value, &Limits::default())
    }

    /// [`Schema::decode`] for a reader with `limits` (depth, and the limits
    /// that raw values of an `Any` or an unknown tag are checked against).
    pub fn decode_with(&self, name: &str, value: &Value, limits: &Limits) -> Result<Decoded, Issue> {
        let item = self.root(name).map_err(Issue::error)?;
        self.decode_type(item.body, value, limits)
    }

    /// Decode `value` with any type of this schema (such as the body of an
    /// instance of a generic type).
    pub fn decode_type(&self, ty: TypeId, value: &Value, limits: &Limits) -> Result<Decoded, Issue> {
        self.decoded(ty, value, limits, Mode::Decode)
    }

    fn decoded(&self, ty: TypeId, value: &Value, limits: &Limits, mode: Mode) -> Result<Decoded, Issue> {
        let mut w = Walker::new(self, ty, *limits, mode, None);
        w.start(value).map_err(Issue::error)?;
        match w.value(value, ty, None) {
            Some(out) if w.issues.is_empty() => Ok(hide(out.changed.as_ref().unwrap_or(value), out.hidden)),
            _ => {
                let first = w.issues.into_iter().next();
                let first = first.unwrap_or_else(|| Issue::error((Code::TypeMismatch, "not a valid value".into())));
                Err(Issue { ends: true, ..first })
            }
        }
    }

    /// Whether `value` has the shape of the type of a definition, no rule
    /// applied: the examples of a rule when it is loaded (rules.md §4.4).
    pub(crate) fn decode_shape(&self, id: InstanceId, value: &Value) -> Result<(), Issue> {
        self.decode_type(self.instance(id).body, value, &Limits::default()).map(drop)
    }

    /// Encode a decoded value with the type `name` (spec §15): the value a
    /// writer writes. A secret in it is refused (`cannot-encode`, at the
    /// secret, spec §15 "Encoding a secret"), also a plain [`Decoded::Value`]
    /// where the type has a `Secret`: see [`Schema::encode_with`].
    /// It is checked with the type as [`Schema::decode`] checks a value, its
    /// rules included, so encoding what was decoded gives the same
    /// value back.
    pub fn encode(&self, name: &str, value: &Decoded) -> Result<Value, Issue> {
        self.encode_with(name, value, &EncodeOptions::default())
    }

    /// [`Schema::encode`], with `options`: with
    /// [`EncodeOptions::reveal_secrets`] every secret is written in full, and
    /// the value is then ordinary data (its canonical form and hash include it).
    pub fn encode_with(&self, name: &str, value: &Decoded, options: &EncodeOptions) -> Result<Value, Issue> {
        let ty = self.root(name).map_err(Issue::error)?.body;
        // A value hidden where the type has no `Secret` is one too. A plain
        // value where it has one is refused by the walk.
        if let (false, Some(path)) = (options.reveal_secrets, self.hidden_path(value, Some(ty))) {
            return Err(Issue {
                ends: true,
                ..Issue::new(Severity::Error, Code::CannotEncode, SECRET_REFUSED.into(), path)
            });
        }
        // A value a rule rejects can't be encoded (spec §15, "Rules").
        let rejected = |e: Issue| match e.rejection() {
            Some(haus::Rejection::Rule { type_id }) => Issue {
                code: Code::CannotEncode,
                message: format!("{} (the rule of {})", e.message, crate::quote(type_id)),
                more: None,
                ..e.clone()
            },
            _ => e,
        };
        let value = value.clone().reveal();
        let mode = Mode::Encode { reveal: options.reveal_secrets };
        let written = self.decoded(ty, &value, &options.limits, mode).map(Decoded::reveal).map_err(rejected)?;
        // Decoding measures nothing, encoding what is written (spec §7.2), at `$`.
        let most = options.limits.max_text_length;
        match written.length() > most as u64 {
            true => {
                let reason = format!("a value written with more than {most} characters");
                Err(Issue { ends: true, ..Issue::error((Code::TextTooLong, reason)) })
            }
            false => Ok(written),
        }
    }

    /// The place of the first hidden value ([`Decoded::Secret`]) in `value`,
    /// which has the type `ty` where it is known, or of the `Secret` of the
    /// type around it: a step into a secret could show a key that is part of it.
    fn hidden_path(&self, value: &Decoded, ty: Option<TypeId>) -> Option<Vec<Segment>> {
        let ty = ty.map(|ty| self.resolve(ty));
        let parts: Vec<(Option<Segment>, &Decoded, Option<TypeId>)> = match (value, ty) {
            (Decoded::Value(_), _) => return None,
            (Decoded::Secret(_), _) | (_, Some(Type::Secret(_))) => return Some(vec![]),
            (Decoded::Array(items), _) => {
                let item = if let Some(Type::Array(item)) = ty { Some(*item) } else { None };
                items.iter().enumerate().map(|(i, x)| (Some(Segment::Index(i)), x, item)).collect()
            }
            (Decoded::Record(fields), _) => {
                let of = |key: &str| match ty? {
                    Type::Map(value) => Some(*value),
                    Type::Record(r) => r.position(key, 0, &self.names).map(|i| r.fields[i].ty),
                    _ => None,
                };
                fields.iter().map(|(k, x)| (Some(Segment::Field(k.as_str().into())), x, of(k))).collect()
            }
            (Decoded::Variant { tag, args }, _) => {
                let payload = match ty {
                    Some(Type::Variant(var)) => var.find(tag, &self.names).map(|case| &case.payload),
                    _ => None,
                };
                let part = |(i, x)| match (payload, ty) {
                    // The record is at the variant's place.
                    (Some(Payload::Record(ty)), _) => (None, x, Some(*ty)),
                    (Some(Payload::Positional(types)), _) => (Some(Segment::Index(i)), x, types.get(i).copied()),
                    (_, Some(Type::Maybe(item))) => (Some(Segment::Index(i)), x, Some(*item)),
                    _ => (Some(Segment::Index(i)), x, None),
                };
                args.iter().enumerate().map(part).collect()
            }
        };
        parts.into_iter().find_map(|(step, x, ty)| {
            let mut path = self.hidden_path(x, ty)?;
            if let Some(step) = step {
                path.insert(0, step);
            }
            Some(path)
        })
    }

    /// Decode the values of a stream (spec §15): each one, on its own, with
    /// the type a `Stream` definition `name` holds (or with `name` itself, if
    /// it isn't one). An error names the value's index: `$[3].total`.
    pub fn decode_stream(&self, name: &str, values: &[Value]) -> Result<Vec<Decoded>, Issue> {
        values.iter().enumerate().map(|(i, v)| self.decode_item(name, i, v)).collect()
    }

    /// Decode the value at `index` of a stream, as it is read (spec §15,
    /// "Streams"): as [`Schema::decode_stream`] decodes each, an error naming
    /// the index. Reading a stream's values one at a time
    /// ([`haus::stream::values`]) and decoding each before reading the next,
    /// an item's error comes before a syntax error in a later item.
    pub fn decode_item(&self, name: &str, index: usize, value: &Value) -> Result<Decoded, Issue> {
        let item = self.root(name).map_err(Issue::error)?;
        self.decode_type(item.body, value, &Limits::default()).map_err(|mut e| {
            e.path.insert(0, Segment::Index(index));
            e
        })
    }

    /// Every problem with `values` (a file's top-level values) as the type
    /// `name`: a `Stream` checks each value, any other type expects exactly
    /// one. Errors and hints, without positions.
    pub fn check(&self, name: &str, values: &[Value]) -> Vec<Issue> {
        self.check_report(name, values, &CheckOptions::default()).issues
    }

    /// [`Schema::check`] with options: every error (spec §14, "Every
    /// error") or only the first, and whether it stopped at [`MAX_ERRORS`].
    pub fn check_report(&self, name: &str, values: &[Value], options: &CheckOptions) -> CheckReport {
        self.guard(name, self.check_mode(name, values, None, options))
    }

    /// [`Schema::check_text`] with options: every error (spec §14, "Every
    /// error") or only the first, and whether it stopped at [`MAX_ERRORS`].
    ///
    /// A document (a type that isn't a `Stream`) with a syntax or limit
    /// error has that one issue. A `Stream` is checked item by item, as a
    /// stream decoder reads it (spec §14, §15): a syntax or limit error ends
    /// the check, after the issues of the items before it, and when stopping
    /// at the first error, an item's error before it is the only error.
    pub fn check_text_report(&self, name: &str, text: &str, options: &CheckOptions) -> CheckReport {
        let mut report = match self.root(name) {
            Ok(root) if root.stream => self.check_stream_text(root.body, text.as_bytes(), text, options),
            _ => self.check_document_text(name, text, options),
        };
        place(&mut report.issues, text);
        self.guard(name, report)
    }

    /// Whether a value of the type `name` can have a secret in it: a tool
    /// that shows the text of data checked with it then shows only what
    /// [`Issue::visible`] allows, and of a syntax error
    /// [without the text](haus::SyntaxError::without_text). For a type that
    /// can't describe a file (unknown, or with parameters), whether the schema has
    /// any `Secret`.
    pub fn has_secret(&self, name: &str) -> bool {
        self.root(name).map_or_else(|_| self.secrets().any(), |root| self.secrets().below(root.body))
    }

    /// The report of a check with the type `name`: if it has no secret,
    /// every line may be shown; if it has, a syntax error has nothing of the text.
    fn guard(&self, name: &str, report: CheckReport) -> CheckReport {
        let guarded = self.has_secret(name);
        let guard = |i: Issue| match (guarded, i.more.as_deref()) {
            (false, _) => Issue { visible: Visible::Line, ..i },
            (true, Some(More::Syntax(e))) => {
                let e = e.clone().without_text();
                Issue { message: e.reason.clone(), more: Some(Box::new(More::Syntax(e))), ..i }
            }
            (true, _) => i,
        };
        CheckReport { issues: report.issues.into_iter().map(guard).collect(), ..report }
    }

    /// [`Schema::check_text_report`] of a file's bytes, which may not be
    /// UTF-8. A document with invalid UTF-8 has that one error; in a
    /// `Stream`, invalid UTF-8 is an error of the item it is in (spec §14,
    /// "Every error"): reported after the issues of the items before it, it
    /// ends the check.
    pub fn check_bytes_report(&self, name: &str, bytes: &[u8], options: &CheckOptions) -> CheckReport {
        if let Ok(text) = std::str::from_utf8(bytes) {
            return self.check_text_report(name, text, options);
        }
        // Places are counted in this text: the same as in `bytes` up to the first byte that isn't UTF-8.
        let text = String::from_utf8_lossy(bytes);
        let mut report = match (self.root(name), haus::parse_bytes(bytes)) {
            (Ok(root), _) if root.stream => self.check_stream_text(root.body, bytes, &text, options),
            (_, Err(e)) => CheckReport { issues: vec![syntax_issue(&text, e)], ..CheckReport::default() },
            (_, Ok(_)) => unreachable!("bytes that aren't UTF-8 don't parse"),
        };
        place(&mut report.issues, &text);
        self.guard(name, report)
    }

    /// A document's text: its one value, checked. The values after it are
    /// parsed too, for a syntax error, but not kept.
    fn check_document_text(&self, name: &str, text: &str, options: &CheckOptions) -> CheckReport {
        let mut values = haus::parse_each(text, &options.limits);
        let read = values.next().transpose().and_then(|first| {
            let more = values.try_fold(0, |n, value| value.map(|_| n + 1))?;
            Ok((first, more))
        });
        match read {
            Err(e) => CheckReport { issues: vec![syntax_issue(text, e)], ..CheckReport::default() },
            Ok((Some(value), 0)) => {
                let node = locate(text, 0);
                self.check_mode(name, &[value], node.as_ref().map(std::slice::from_ref), options)
            }
            Ok((first, more)) => {
                let issue = match self.root(name) {
                    Ok(_) => not_one_value(name, usize::from(first.is_some()) + more, locate(text, 1).as_ref()),
                    Err(e) => Issue::error(e),
                };
                CheckReport { issues: vec![issue], ..CheckReport::default() }
            }
        }
    }

    /// A stream's text (which may not be UTF-8), checked item by item: its
    /// items are read one at a time from `bytes`, each parsed, then checked,
    /// and none kept, up to a syntax or limit error. Places are in `text`,
    /// which is `bytes` up to the error.
    fn check_stream_text(&self, body: TypeId, bytes: &[u8], text: &str, options: &CheckOptions) -> CheckReport {
        let mut check = StreamCheck::new(self, body, *options);
        let mut reader = Reader::new(StreamOptions { limits: options.limits, require_terminator: false });
        let mut issues = vec![];
        // The current item's text: from `start`, up to the comma of the last part pushed.
        let (mut start, mut end) = (0, 0);
        let mut failed = None;
        // An item ends only at a top-level comma, and a comma never waits for
        // more input: each part that ends at one completes at most one item.
        for part in bytes.split_inclusive(|&b| b == b',') {
            end += part.len();
            match reader.push(part) {
                Ok(values) => values.iter().for_each(|v| {
                    issues.extend(check.located(v, text, start..end));
                    start = end;
                }),
                Err(e) => {
                    failed = Some(e);
                    break;
                }
            }
            if check.done() {
                break;
            }
        }
        if failed.is_none() && !check.done() {
            match reader.finish() {
                Ok(values) => values.iter().for_each(|v| issues.extend(check.located(v, text, start..text.len()))),
                Err(e) => failed = Some(e),
            }
        }
        if let Some(e) = failed.filter(|_| !check.done()) {
            issues.push(syntax_issue(text, e));
        }
        CheckReport { issues, stopped: check.stopped(), hints_left_out: check.hints_left_out }
    }

    /// A check of a stream's values one at a time, as they arrive (spec §14,
    /// "Every error"; §15, "Streams"): `haus check -` on standard input. The
    /// values are checked with the type a `Stream` definition `name` holds
    /// (or with `name` itself, if it isn't one), each at `$[i]`. The cap on
    /// errors ([`MAX_ERRORS`]) is one for all of them.
    pub fn check_stream(&self, name: &str, options: &CheckOptions) -> Result<StreamCheck<'_>, Issue> {
        let root = self.root(name).map_err(Issue::error)?;
        Ok(StreamCheck::new(self, root.body, *options))
    }

    /// Every problem with the data file `text` as the type `name`, with
    /// positions: a syntax error, or what [`Schema::check`] finds.
    pub fn check_text(&self, name: &str, text: &str) -> Vec<Issue> {
        self.check_text_with(name, text, &Limits::default())
    }

    /// [`Schema::check_text`], parsing with `limits`.
    pub fn check_text_with(&self, name: &str, text: &str, limits: &Limits) -> Vec<Issue> {
        self.check_text_report(name, text, &CheckOptions { first: false, limits: *limits }).issues
    }

    fn check_mode(&self, name: &str, values: &[Value], nodes: Option<&[Node]>, options: &CheckOptions) -> CheckReport {
        let root = match self.root(name) {
            Ok(root) => root,
            Err(e) => return CheckReport { issues: vec![Issue::error(e)], ..CheckReport::default() },
        };
        let node = |i: usize| nodes.and_then(|n| n.get(i));
        if root.stream {
            let mut check = StreamCheck::new(self, root.body, *options);
            let issues = values.iter().enumerate().flat_map(|(i, v)| check.item(v, node(i))).collect();
            return CheckReport { issues, stopped: check.stopped(), hints_left_out: check.hints_left_out };
        }
        let [value] = values else {
            return CheckReport { issues: vec![not_one_value(name, values.len(), node(1))], ..CheckReport::default() };
        };
        let mode = if options.first { Mode::First } else { Mode::Check };
        let mut w = Walker::new(self, root.body, options.limits, mode, nodes);
        if let Err(e) = w.start(value) {
            return CheckReport { issues: vec![Issue::error(e)], ..CheckReport::default() };
        }
        w.value(value, root.body, node(0));
        CheckReport { issues: w.issues, stopped: w.capped, hints_left_out: w.hints_left_out }
    }

    /// What a whole file is checked with: a definition without parameters.
    fn root(&self, name: &str) -> Result<Root, (Code, String)> {
        let def = self
            .definition(name)
            .ok_or_else(|| (Code::UnknownType, format!("the schema has no type {}", crate::quote(name))))?;
        if !def.params.is_empty() {
            return Err((
                Code::WrongArity,
                format!("{} needs arguments, so it can't describe a whole file", crate::quote(name)),
            ));
        }
        // The definition itself, whose rule is checked (rules.md §9.1); a Stream's values as its item type.
        let instance = self.instance(def.template);
        let ruled = !instance.stream && self.type_rule(def.template).is_some();
        let body = if ruled { instance.refers } else { instance.body };
        Ok(Root { stream: instance.stream, body })
    }
}

/// The type a whole file is checked with, and whether it is a stream of them.
struct Root {
    stream: bool,
    body: TypeId,
}

/// A check of a stream's values one at a time ([`Schema::check_stream`]):
/// each value is checked when it arrives, and the check ends at the cap on
/// errors, or at the first error with [`CheckOptions::first`].
pub struct StreamCheck<'s> {
    schema: &'s Schema,
    body: TypeId,
    options: CheckOptions,

    /// The index of the next value.
    index: usize,
    /// The errors so far, every value's together.
    errors: usize,
    /// An error past [`MAX_ERRORS`] was found.
    capped: bool,
    /// Nothing more is checked: at the cap, the first error with `first`, or a fatal error.
    done: bool,
    /// The hints reported so far, every value's together.
    hints: usize,
    /// The hints found past [`MAX_HINTS`], every value's together.
    hints_left_out: usize,
}

impl<'s> StreamCheck<'s> {
    fn new(schema: &'s Schema, body: TypeId, options: CheckOptions) -> StreamCheck<'s> {
        StreamCheck {
            schema,
            body,
            options,
            index: 0,
            errors: 0,
            capped: false,
            done: false,
            hints: 0,
            hints_left_out: 0,
        }
    }

    /// The hints found so far past [`MAX_HINTS`] (one cap for the whole
    /// stream): counted, not reported.
    pub fn hints_left_out(&self) -> usize {
        self.hints_left_out
    }

    /// The issues of the next value, without positions; none once the check is [done](Self::done).
    pub fn check(&mut self, value: &Value) -> Vec<Issue> {
        self.item(value, None)
    }

    /// The issues of the next value, parsed from `text` (its text in the
    /// stream, comments and comma included), with spans and positions in `text`.
    pub fn check_text(&mut self, value: &Value, text: &str) -> Vec<Issue> {
        let mut issues = self.located(value, text, 0..text.len());
        place(&mut issues, text);
        issues
    }

    /// Whether the check is over: at the cap ([`StreamCheck::stopped`]), or
    /// at the first error when stopping there. Later values aren't checked.
    pub fn done(&self) -> bool {
        self.done
    }

    /// Whether the check stopped at [`MAX_ERRORS`] errors, with more to report.
    pub fn stopped(&self) -> bool {
        self.capped
    }

    /// The next value, parsed from `text[range]`: its issues with spans in `text`.
    fn located(&mut self, value: &Value, text: &str, range: Range<usize>) -> Vec<Issue> {
        let node = locate(&text[range.clone()], 0);
        let mut issues = self.item(value, node.as_ref());
        for span in issues.iter_mut().filter_map(|i| i.span.as_mut()) {
            *span = span.start + range.start..span.end + range.start;
        }
        issues
    }

    /// The issues of the next value, at `$[i]`, with `node` its place in its text.
    fn item(&mut self, value: &Value, node: Option<&Node>) -> Vec<Issue> {
        if self.done {
            return vec![];
        }
        let index = self.index;
        self.index += 1;
        let mode = if self.options.first { Mode::First } else { Mode::Check };
        let mut w = Walker::new(self.schema, self.body, self.options.limits, mode, node.map(std::slice::from_ref));
        (w.errors, w.hints, w.hints_left_out) = (self.errors, self.hints, self.hints_left_out);
        w.path.push(Step::Index(index));
        match w.start(value) {
            Ok(()) => {
                w.value(value, self.body, node);
            }
            Err((code, message)) => {
                w.report(code, message, At(span(node), Visible::Nothing));
                w.fatal = true;
            }
        }
        (self.errors, self.hints, self.hints_left_out) = (w.errors, w.hints, w.hints_left_out);
        self.capped |= w.capped;
        self.done = w.fatal || w.capped || (self.options.first && self.errors > 0);
        w.issues
    }
}

/// `not-one-value`: a document of the type `name` with `found` values, at
/// the second, `node`, if there is one.
fn not_one_value(name: &str, found: usize, node: Option<&Node>) -> Issue {
    let message = format!("expected one value ({} is not a Stream), found {found}", crate::quote(name));
    Issue { span: span(node), ..Issue::error((Code::NotOneValue, message)) }
}

/// The issue of a syntax or limit error of `text`: it ends the check.
fn syntax_issue(text: &str, e: SyntaxError) -> Issue {
    let next = text.get(e.offset..).and_then(|rest| rest.chars().next());
    let end = next.map_or(e.offset, |c| e.offset + c.len_utf8());
    Issue {
        span: Some(e.offset..end),
        position: Some(Position { line: e.line, column: e.column }),
        ..Issue::new(Severity::Error, e.code, e.reason.clone(), vec![])
    }
    .with_syntax(e)
}

/// Spans and positions in `text` for the issues that have no position yet;
/// one without a span is at the start of the file (an empty file, say).
fn place(issues: &mut [Issue], text: &str) {
    let mut unplaced: Vec<&mut Issue> = issues.iter_mut().filter(|i| i.position.is_none()).collect();
    let first = 0..text.chars().next().map_or(0, char::len_utf8);
    let offsets: Vec<usize> = (unplaced.iter_mut()).map(|i| i.span.get_or_insert(first.clone()).start).collect();
    for (i, (line, column)) in unplaced.into_iter().zip(positions(text, &offsets)) {
        i.position = Some(Position { line, column });
    }
}

/// Why a secret isn't written.
const SECRET_REFUSED: &str = "a Secret is not written unless secrets are revealed (EncodeOptions::reveal_secrets)";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mode {
    /// Stop at the first error; build the decoded value.
    Decode,
    /// Decode a value to be written: its numbers, as they are written, are
    /// within the limits too (spec §9.8). A decoder takes a number whatever
    /// the length of the one spelling it is decoded to (`1e20` as a `Float64`).
    /// Whatever is where the type has a `Secret` is refused, unless secrets
    /// are to be revealed (spec §15, "Encoding a secret").
    Encode { reveal: bool },
    /// Report every problem and the hints, up to [`MAX_ERRORS`] errors.
    Check,
    /// Check, and stop at the first error, keeping the hints before it.
    First,
}

type Loc<'n> = Option<&'n Node>;

struct Walker<'s, 'v> {
    schema: &'s Schema,
    /// The type of the whole value.
    root: TypeId,
    limits: Limits,
    mode: Mode,
    issues: Vec<Issue>,
    /// Where the walk is, borrowing the keys of the value: an issue shares them.
    path: Vec<Step<'v>>,
    /// The steps taken (spec §15), and the most there may be.
    steps: u64,
    most: u64,
    /// The steps are exceeded: nothing more is checked.
    fatal: bool,
    /// The errors in `issues`.
    errors: usize,
    /// An error past [`MAX_ERRORS`] was found: nothing more is checked.
    capped: bool,
    /// The hints in `issues`.
    hints: usize,
    /// The hints found past [`MAX_HINTS`]: counted, not reported.
    hints_left_out: usize,
    located: bool,
    /// For the records being walked, innermost last, the place in its type of
    /// each of their fields, [`NOT_LISTED`] for one the type doesn't list. A
    /// record's are on top while its fields are walked.
    places: Vec<u32>,
    /// How many `Secret`s the walk is inside, and whether there is an error
    /// in the outermost: nothing is reported in one, and it is walked only
    /// up to its first error, which is all that is said of it.
    in_secrets: usize,
    broken: bool,
    /// When only checking: how many types with a rule the walk is
    /// inside. Their values are built as decoding builds them, so that a
    /// rule is handed the same value either way (packages.md §6).
    in_rules: usize,
}

/// In [`Walker::places`]: a field the record type doesn't list.
const NOT_LISTED: u32 = u32::MAX;

/// What the walk gives for a value: the value decoded, and when decoding
/// where its secrets are.
struct Out {
    /// None if decoding gives the value as it is, which most values are, or
    /// when the walk only checks: a value is built only where it changes.
    changed: Option<Value>,
    hidden: Option<Hidden>,
}

impl Out {
    /// The value as it is.
    const SAME: Out = Out { changed: None, hidden: None };

    fn changed(value: Value) -> Out {
        Out { changed: Some(value), hidden: None }
    }
}

/// The parts of a container as decoding gives them, and which of them have a
/// secret: those `given`, copied when the first one changes.
struct Parts<'v, T> {
    given: &'v [T],
    /// How many of `given` were taken, when none has changed.
    same: usize,
    changed: Option<Vec<T>>,
    hidden: Vec<(usize, Hidden)>,
}

impl<'v, T: Clone> Parts<'v, T> {
    fn of(given: &'v [T]) -> Parts<'v, T> {
        Parts { given, same: 0, changed: None, hidden: vec![] }
    }

    /// The parts so far, as a list of their own.
    #[inline(never)]
    fn copied(&mut self) -> &mut Vec<T> {
        self.changed.get_or_insert_with(|| {
            let mut parts = Vec::with_capacity(self.given.len());
            parts.extend_from_slice(&self.given[..self.same]);
            parts
        })
    }

    /// The next part, `given`: as it is, or what `changed` makes of the value it has become.
    fn push(&mut self, given: &T, x: Out, changed: impl FnOnce(Value) -> T) {
        if let Some(hidden) = x.hidden {
            self.hidden.push((self.changed.as_ref().map_or(self.same, Vec::len), hidden));
        }
        match (x.changed, &mut self.changed) {
            (None, None) => self.same += 1,
            (None, Some(parts)) => parts.push(given.clone()),
            (Some(value), _) => self.copied().push(changed(value)),
        }
    }

    /// The value that `make` makes of the parts, if any changed.
    fn out(self, make: impl FnOnce(Vec<T>) -> Value) -> Out {
        let hidden = (!self.hidden.is_empty()).then_some(Hidden::In(self.hidden));
        Out { changed: self.changed.map(make), hidden }
    }
}

// The values decoding gives are made from the parts of the value decoded,
// and are no deeper than it: within the limits every value that exists is.

/// An array of `items`, parts of a value decoded.
fn array(items: Vec<Value>) -> Value {
    haus::List::of_decoded(items).into()
}

/// The variant `tag` with `args`, parts of a value decoded.
fn variant(tag: &Tag, args: Vec<Value>) -> Value {
    Value::Variant { tag: tag.clone(), args: haus::List::of_decoded(args) }
}

/// The variant `tag` whose one argument decodes to `x`.
fn tagged(tag: &Tag, x: Out) -> Out {
    Out { changed: x.changed.map(|x| variant(tag, vec![x])), hidden: x.hidden.map(|h| Hidden::In(vec![(0, h)])) }
}

/// A record of fields taken from a record read, whose keys are unique.
fn record(fields: Vec<(String, Value)>) -> Value {
    haus::Record::of_decoded(fields).into()
}

impl<'s, 'v> Walker<'s, 'v> {
    fn new(schema: &'s Schema, root: TypeId, limits: Limits, mode: Mode, nodes: Option<&[Node]>) -> Walker<'s, 'v> {
        Walker {
            schema,
            root,
            limits,
            mode,
            issues: vec![],
            path: vec![],
            steps: 0,
            most: 0,
            fatal: false,
            errors: 0,
            capped: false,
            hints: 0,
            hints_left_out: 0,
            located: nodes.is_some(),
            places: vec![],
            in_secrets: 0,
            broken: false,
            in_rules: 0,
        }
    }

    /// Before `value` is walked: it is no deeper than the depth limit, which
    /// this binding supports, so the walk, which goes no deeper than the
    /// value, fits the stack; and the steps that walking it may take.
    fn start(&mut self, value: &Value) -> Result<(), (Code, String)> {
        if let Some(reason) = self.limits.unsupported() {
            return Err((Code::UnsupportedDepth, reason));
        }
        let max = self.limits.max_depth;
        if value.depth() > max {
            return Err((Code::NestingTooDeep, format!("value nested deeper than {max} levels")));
        }
        self.most = Input::of(value).most_steps();
        Ok(())
    }

    fn decoding(&self) -> bool {
        matches!(self.mode, Mode::Decode | Mode::Encode { .. })
    }

    /// Whether the walk builds the value decoded: when decoding, and inside
    /// a type with a rule, which is handed that value.
    fn building(&self) -> bool {
        self.decoding() || self.in_rules > 0
    }

    /// Whether to stop: after a fatal error, the first error when decoding,
    /// with [`CheckOptions::first`] or in a secret, or an error past [`MAX_ERRORS`].
    fn stopped(&self) -> bool {
        self.fatal
            || self.capped
            || self.broken
            || (self.mode == Mode::First && self.errors > 0)
            || (self.decoding() && !self.issues.is_empty())
    }

    /// Whether the value walked can have a secret in it, somewhere.
    fn guarded(&self) -> bool {
        self.schema.secrets().below(self.root)
    }

    /// What of `v`, in the place of a value of the type `ty`, an issue at it
    /// may show: nothing if it may be, or have in it, a secret; also of a
    /// container put where another value goes, whose parts have no type.
    fn visible(&self, v: &Value, ty: TypeId) -> Visible {
        match is_container(v) || self.schema.secrets().below(ty) {
            true => Visible::Nothing,
            false => Visible::Span,
        }
    }

    /// What `v` is, for the message of an issue in the place of a value of
    /// the type `ty`: without what it says if it may be a secret.
    fn found(&self, v: &Value, ty: TypeId) -> String {
        if self.schema.secrets().below(ty) { kind(v).into() } else { found(v) }
    }

    fn report(&mut self, code: Code, message: String, at: At) {
        self.report_more(code, message, None, at);
    }

    /// An error at `at`. The walk ends soon after the first one past
    /// [`MAX_ERRORS`], so what a message costs is paid a few hundred times.
    fn report_more(&mut self, code: Code, message: String, more: Option<More>, at: At) {
        if self.in_secrets > 0 {
            // Messages quote values, keys and tags of the data, and paths may name keys.
            self.broken = true;
        } else if self.errors >= MAX_ERRORS {
            // One error more than the cap: say that the check stopped (spec §14, "Every error").
            self.capped = true;
        } else {
            self.errors += 1;
            self.issue(Severity::Error, code, message, more, at);
        }
    }

    /// A hint at `at`, if one is shown there: none when decoding, nor in a
    /// secret. Past their cap hints are counted, not reported, and never stop
    /// the check (spec §14), however many there are: the message is made only
    /// for one that is shown.
    fn hint(&mut self, code: Code, at: At, message: impl FnOnce(&Self) -> String) {
        if self.decoding() || self.in_secrets > 0 {
            return;
        }
        if self.hints >= MAX_HINTS {
            self.hints_left_out += 1;
            return;
        }
        self.hints += 1;
        let message = message(self);
        self.issue(Severity::Hint, code, message, None, at);
    }

    fn issue(&mut self, severity: Severity, code: Code, message: String, more: Option<More>, At(span, visible): At) {
        let span = span.filter(|_| self.located).map(|s| s.start..s.end.max(s.start + 1));
        self.issues.push(Issue {
            span,
            visible: if self.guarded() { visible } else { Visible::Line },
            more: more.map(Box::new),
            ..Issue::new(severity, code, message, self.path.iter().map(Step::segment).collect())
        });
    }

    /// An error at a value that `visible` says what to show of.
    fn error<T>(&mut self, code: Code, message: String, loc: Loc, visible: Visible) -> Option<T> {
        self.report(code, message, At(span(loc), visible));
        None
    }

    /// A `wrong-payload` error, with a hint that says what `tag` takes. Its
    /// `args` have no type, if there are any.
    fn wrong_payload<T>(&mut self, message: String, fix: String, args: &[Value], loc: Loc) -> Option<T> {
        let visible = if args.is_empty() { Visible::Span } else { Visible::Nothing };
        self.report_more(Code::WrongPayload, message, Some(More::Fix(fix)), At(span(loc), visible));
        None
    }

    /// What `tag` takes, as a hint: `Point takes 2 arguments (Float64, Float64): write `Point(…, …)`.`
    fn payload_fix(&self, tag: &str, payload: &Payload) -> String {
        let tag = crate::quote(tag);
        match payload {
            Payload::None => format!("{tag} takes no payload: write `{tag}`."),
            Payload::Record(ty) => match self.schema.resolve(*ty) {
                Type::Record(r) => self.record_fix(&tag, r),
                _ => format!("{tag} takes one argument, a record: write `{tag} {{ … }}`."),
            },
            Payload::Positional(items) => {
                let n = items.len();
                let s = if n == 1 { "" } else { "s" };
                let holes = vec!["…"; n.min(SHOWN)].join(", ");
                format!("{tag} takes {n} argument{s} ({}): write `{tag}({holes})`.", self.described(items))
            }
        }
    }

    /// The first few of `types`, described.
    fn described(&self, types: &[TypeId]) -> String {
        let shown: Vec<String> = types.iter().take(SHOWN).map(|&t| self.schema.describe(t)).collect();
        shown.join(", ") + if types.len() > SHOWN { ", …" } else { "" }
    }

    /// What a record case takes, as a hint: `Circle takes one argument, a record { r: Float64 }: …`.
    fn record_fix(&self, tag: &str, r: &Record) -> String {
        let field = |f: &crate::types::Field| {
            format!("{}{}: {}", quote_key(&f.key), if f.optional { "?" } else { "" }, self.schema.describe(f.ty))
        };
        let fields: Vec<String> = r.fields.iter().take(SHOWN).map(field).collect();
        let more = if r.fields.len() > SHOWN { ", …" } else { "" };
        let record = match fields.is_empty() {
            true => "{}".to_owned(),
            false => format!("{{ {}{more} }}", fields.join(", ")),
        };
        format!("{tag} takes one argument, a record {record}: write `{tag} {{ … }}`.")
    }

    /// `n` more steps; fails when there are more than any schema needs.
    #[inline]
    fn step(&mut self, n: u64) -> Option<()> {
        self.steps = self.steps.saturating_add(n);
        if self.steps > self.most { self.exceeded() } else { Some(()) }
    }

    #[cold]
    fn exceeded(&mut self) -> Option<()> {
        let e = haus::meter::exceeded(self.most);
        self.report(e.code, e.reason, At(None, Visible::Nothing));
        self.fatal = true;
        None
    }

    /// `f` on a part of the value, at `step`.
    fn child<T>(&mut self, step: Step<'v>, f: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
        self.path.push(step);
        let out = f(self);
        self.path.pop();
        out
    }

    /// The value made by `f`, which decoding gives in place of the one walked, when it is built.
    fn changed(&self, f: impl FnOnce() -> Value) -> Out {
        if self.building() { Out::changed(f()) } else { Out::SAME }
    }

    /// The number `text` as decoding gives it: `whole`, what [`whole`] gave for it.
    fn integer(&self, text: &Number, whole: &str) -> Out {
        match whole.len() == text.len() {
            true => Out::SAME,
            false => self.changed(|| 0.into()),
        }
    }

    // The walk recurses through `value`, `shape`, `child` and the containers'
    // methods once per level of the value, so these keep their frames small
    // (the depth limit must fit a thread's stack in a debug build too): work
    // done only after a problem, or for a type with a rule, is in
    // methods of its own, and the parts of a container are walked by plain
    // loops, not iterator adapters, whose calls would each add a frame.

    /// `v` with the type `ty`: the value decoded (when it is built), or None after a problem.
    fn value(&mut self, v: &'v Value, ty: TypeId, loc: Loc) -> Option<Out> {
        if self.stopped() {
            return None;
        }
        self.step(1 + characters(v))?;
        self.typed(v, ty, loc)
    }

    /// [`Walker::value`], once the steps of the value itself are counted.
    fn typed(&mut self, v: &'v Value, ty: TypeId, loc: Loc) -> Option<Out> {
        let schema = self.schema;
        let mut body = ty;
        if let Type::Ref(name) = schema.ty(ty) {
            // The last of its names, whose body is none: the others have no rule.
            let head = schema.instance(*name).head;
            body = schema.instance(head).body;
            if let Some(rule) = schema.type_rule(head) {
                return self.ruled(v, body, ty, (rule, head), loc);
            }
        }
        match schema.ty(body) {
            Type::Secret(item) => self.secret(v, *item, loc),
            _ => self.shape(v, body, ty, loc),
        }
    }

    /// A value of a type with a rule (spec/rules.md §9): its shape, `body`,
    /// then the rule on the value decoded, which is built also when only
    /// checking, after its parts and before any codec. One the rule rejects is
    /// `rule-rejected`, at the place of the type, with its id; the message is
    /// the rule's.
    #[inline(never)]
    fn ruled(
        &mut self,
        v: &'v Value,
        body: TypeId,
        ty: TypeId,
        (rule, id): (&TypeRule, InstanceId),
        loc: Loc,
    ) -> Option<Out> {
        self.in_rules += 1;
        let out = self.shape(v, body, ty, loc);
        self.in_rules -= 1;
        self.checked(v, out?, (rule, id), ty, loc)
    }

    /// The value decoded, if the rule of its type accepts it.
    #[inline(never)]
    fn checked(
        &mut self,
        v: &Value,
        out: Out,
        (rule, id): (&TypeRule, InstanceId),
        ty: TypeId,
        loc: Loc,
    ) -> Option<Out> {
        let mut steps = 0;
        let checked = rule.program.check(rule.index, out.changed.as_ref().unwrap_or(v), &mut steps);
        self.step(steps)?;
        if let Err(reason) = checked {
            let rejected = More::Rule { type_id: self.schema.instance(id).id.clone() };
            // Every part of it has a type.
            let visible = if self.schema.secrets().below(ty) { Visible::Nothing } else { Visible::Span };
            self.report_more(Code::RuleRejected, reason, Some(rejected), At(span(loc), visible));
            return None;
        }
        Some(out)
    }

    /// `v` with the type `t`, no name and no secret, which `ty` stands for.
    fn shape(&mut self, v: &'v Value, t: TypeId, ty: TypeId, loc: Loc) -> Option<Out> {
        match (self.schema.ty(t), v) {
            (Type::Builtin(b), _) if matches!(self.mode, Mode::Encode { .. }) => self.written(v, *b, ty, loc),
            (Type::Builtin(b), _) => self.builtin(v, *b, ty, loc),
            (Type::Time(name), _) => self.time(v, name, ty, loc),
            (Type::Array(item), Value::Array(items)) => {
                self.items(items, iter::repeat(*item), loc).map(|parts| parts.out(array))
            }
            (Type::Map(value), Value::Record(fields)) => self.entries(fields.as_slice(), *value, loc),
            (Type::Maybe(item), _) => self.maybe(v, *item, ty, loc),
            (Type::Record(r), Value::Record(fields)) => self.record(fields.as_slice(), r, t, loc),
            (Type::Variant(var), Value::Variant { tag, args }) => match var.find(tag, &self.schema.names) {
                Some(case) => self.case(tag, args, case, loc),
                None => self.unlisted_tag(v, tag, var, ty, loc),
            },
            // No value is checked with the template of a generic type.
            (Type::Param(_) | Type::Applied(..), _) => Some(Out::SAME),
            (Type::Ref(_) | Type::Secret(_), _) => unreachable!("neither a name nor a secret"),
            _ => self.mismatch(v, ty, loc),
        }
    }

    /// The parts of an array or a positional payload, each with its type, at
    /// the indices 0, 1, …: each one is walked, also after a problem in one
    /// before it, and None if any had a problem.
    #[inline(never)]
    fn items(&mut self, items: &'v [Value], types: impl Iterator<Item = TypeId>, loc: Loc) -> Option<Parts<'v, Value>> {
        let (mut out, mut ok) = (Parts::of(items), true);
        for (i, (x, t)) in items.iter().zip(types).enumerate() {
            if self.stopped() {
                return None;
            }
            match self.child(Step::Index(i), |w| w.value(x, t, item_of(loc, i))) {
                Some(decoded) => out.push(x, decoded, |x| x),
                None => ok = false,
            }
        }
        ok.then_some(out)
    }

    /// A map's entries, each value with the type `value`, walked as [`Walker::items`] walks parts.
    #[inline(never)]
    fn entries(&mut self, fields: &'v [(String, Value)], value: TypeId, loc: Loc) -> Option<Out> {
        let (mut out, mut ok) = (Parts::of(fields), true);
        for (i, field) in fields.iter().enumerate() {
            if self.stopped() {
                return None;
            }
            let (k, x) = field;
            let at = field_of(loc, i).map(|(_, n)| n);
            match self.child(Step::field(k), |w| w.value(x, value, at)) {
                Some(decoded) => out.push(field, decoded, |x| (k.clone(), x)),
                None => ok = false,
            }
        }
        ok.then(|| out.out(record))
    }

    /// `v` with the type `ty`, `Maybe item`.
    #[inline(never)]
    fn maybe(&mut self, v: &'v Value, item: TypeId, ty: TypeId, loc: Loc) -> Option<Out> {
        match v {
            Value::Variant { tag, args } if tag == "None" && args.is_empty() => Some(Out::SAME),
            Value::Variant { tag, args } if tag == "Some" && args.len() == 1 => {
                self.items(args, iter::once(item), loc).map(|parts| parts.out(|xs| variant(tag, xs)))
            }
            _ => self.not_maybe(v, item, ty, loc),
        }
    }

    /// `v` with the type `ty`, `Maybe item`, isn't `None` or `Some(…)`.
    #[inline(never)]
    fn not_maybe(&mut self, v: &Value, item: TypeId, ty: TypeId, loc: Loc) -> Option<Out> {
        // `Some` and `None` themselves are no secret.
        let named = matches!(v, Value::Variant { tag, .. } if tag == "None" || tag == "Some");
        let found = if named { found(v) } else { self.found(v, ty) };
        let message = format!("expected None or Some(…) ({}), found {found}", self.schema.describe(ty));
        let fix = match v {
            Value::Variant { tag, .. } if tag == "None" => Some(self.payload_fix(tag, &Payload::None)),
            Value::Variant { tag, .. } if tag == "Some" => {
                Some(self.payload_fix(tag, &Payload::Positional([item].into())))
            }
            _ => None,
        };
        let at = At(span(loc), self.visible(v, ty));
        self.report_more(not_case(v, &["None", "Some"]), message, fix.map(More::Fix), at);
        None
    }

    #[inline(never)]
    fn mismatch<T>(&mut self, v: &Value, ty: TypeId, loc: Loc) -> Option<T> {
        self.mismatch_as(Code::TypeMismatch, v, ty, loc)
    }

    fn mismatch_as<T>(&mut self, code: Code, v: &Value, ty: TypeId, loc: Loc) -> Option<T> {
        let message = format!("expected {}, found {}", self.schema.describe(ty), self.found(v, ty));
        self.error(code, message, loc, self.visible(v, ty))
    }

    /// A `Secret item`, and the `Secret`s directly around one another in it,
    /// one step each: what's inside is checked up to the first problem, for
    /// which there is one error at the secret, with its type only. When
    /// decoding, the result hides it ([`Decoded`]).
    #[inline(never)]
    fn secret(&mut self, v: &'v Value, item: TypeId, loc: Loc) -> Option<Out> {
        if self.mode == (Mode::Encode { reveal: false }) {
            return self.error(Code::CannotEncode, SECRET_REFUSED.into(), loc, Visible::Nothing);
        }
        let mut inside = item;
        self.step(1)?;
        while let Type::Secret(next) = self.schema.resolve(inside) {
            self.step(1)?;
            inside = *next;
        }
        self.in_secrets += 1;
        let out = self.typed(v, inside, loc);
        self.in_secrets -= 1;
        if self.in_secrets == 0 && std::mem::take(&mut self.broken) {
            return self.broken_secret(item, loc);
        }
        let out = out?;
        Some(Out { hidden: self.decoding().then_some(Hidden::Here), ..out })
    }

    #[cold]
    #[inline(never)]
    fn broken_secret<T>(&mut self, item: TypeId, loc: Loc) -> Option<T> {
        let message = format!("expected {} (a Secret: the value is not shown)", self.schema.describe(item));
        self.error(Code::InvalidSecret, message, loc, Visible::Nothing)
    }

    /// A value of a built-in type that is written: a number is within the encoder's limits.
    #[inline(never)]
    fn written(&mut self, v: &Value, b: Builtin, ty: TypeId, loc: Loc) -> Option<Out> {
        let out = self.builtin(v, b, ty, loc)?;
        if let Value::Number(n) = out.changed.as_ref().unwrap_or(v)
            && let Err(e) = Encoder::new(&self.limits).number(n)
        {
            return self.encode_error(e, loc);
        }
        Some(out)
    }

    #[inline(never)]
    fn builtin(&mut self, v: &Value, b: Builtin, ty: TypeId, loc: Loc) -> Option<Out> {
        let name = b.name();
        match (b, v) {
            (Builtin::Any, _) => self.raw(v, loc),
            (Builtin::String, Value::String(_)) | (Builtin::Bytes, Value::Bytes(_)) => Some(Out::SAME),
            (Builtin::Bool, Value::Variant { tag, args }) if args.is_empty() && (tag == "True" || tag == "False") => {
                Some(Out::SAME)
            }
            (Builtin::Float32 | Builtin::Float64, Value::Variant { tag, args })
                if args.is_empty() && matches!(tag.as_str(), "NaN" | "Infinity" | "NegInfinity") =>
            {
                Some(Out::SAME)
            }
            (Builtin::Bool, Value::Variant { tag, args }) if tag == "True" || tag == "False" => {
                let message = format!("expected {}, found {}", self.schema.describe(ty), found(v));
                let fix = self.payload_fix(tag, &Payload::None);
                self.wrong_payload(message, fix, args, loc)
            }
            (Builtin::Bool, Value::Variant { .. }) => self.mismatch_as(not_case(v, &["True", "False"]), v, ty, loc),
            (Builtin::Float64 | Builtin::Float32, Value::Number(text)) if spelled(text, digits(b)) => Some(Out::SAME),
            (Builtin::Float64, Value::Number(text)) => self.float(text.parse::<f64>(), text, name, v, ty, loc),
            (Builtin::Float32, Value::Number(text)) => self.float(text.parse::<f32>(), text, name, v, ty, loc),
            (Builtin::Decimal, Value::Number(text)) => match Encoder::new(&self.limits).number(text) {
                Ok(_) => Some(Out::SAME),
                Err(_) => self.mismatch(v, ty, loc),
            },
            (Builtin::Int, Value::Number(text)) => match whole(text) {
                Some(n) => Some(self.integer(text, n)),
                None => self.not_whole(name, text, loc),
            },
            (_, Value::Number(text)) if range(b).is_some() => {
                let Some(n) = whole(text) else {
                    return self.not_whole(name, text, loc);
                };
                let (min, max) = range(b).unwrap_or((0, 0));
                match n.parse::<i128>() {
                    Ok(x) if (min..=max).contains(&x) => Some(self.integer(text, n)),
                    _ => {
                        let message = format!("{} is out of range for {name} ({min} to {max})", crate::quote(text));
                        self.error(Code::OutOfRange, message, loc, Visible::Span)
                    }
                }
            }
            _ => self.mismatch(v, ty, loc),
        }
    }

    fn not_whole<T>(&mut self, name: &str, text: &str, loc: Loc) -> Option<T> {
        let message = format!("expected a whole number ({name}), found {}", crate::quote(text));
        self.error(Code::NotAnInteger, message, loc, Visible::Span)
    }

    /// A float: the nearest value of the type, written in its one spelling (spec §15).
    fn float<F: Encode + FloatLike>(
        &mut self,
        parsed: Result<F, std::num::ParseFloatError>,
        text: &str,
        name: &str,
        v: &Value,
        ty: TypeId,
        loc: Loc,
    ) -> Option<Out> {
        match parsed {
            Ok(x) if x.finite() => match self.building() {
                // Its spelling is no part of the input: only an encoder's limits hold for it.
                true => match x.encode_with(Encoder::new(&Limits::default())) {
                    Ok(out) => Some(Out::changed(out)),
                    Err(e) => self.encode_error(e, loc),
                },
                false => Some(Out::SAME),
            },
            Ok(_) => self.error(
                Code::OutOfRange,
                format!("{} is too large for {name}", crate::quote(text)),
                loc,
                Visible::Span,
            ),
            Err(_) => self.mismatch(v, ty, loc),
        }
    }

    /// A raw value kept as it is (an `Any`, an unknown tag), its parts
    /// counted as they are kept (spec §9.8).
    #[inline(never)]
    fn raw(&mut self, v: &Value, loc: Loc) -> Option<Out> {
        // The value itself is counted already.
        let Input { values, characters: all } = Input::of(v);
        self.step(values - 1 + all - characters(v))?;
        match Encoder::new(&self.limits).check(v) {
            Ok(()) => Some(Out::SAME),
            Err(e) => self.encode_error(e, loc),
        }
    }

    /// A value a writer doesn't take: the writer's error, a decoding error
    /// here (what a writer can't encode is of the wrong type for a reader).
    fn encode_error<T>(&mut self, e: EncodeError, loc: Loc) -> Option<T> {
        let code = if e.code == Code::CannotEncode { Code::TypeMismatch } else { e.code };
        self.error(code, e.to_string(), loc, Visible::Nothing)
    }

    #[inline(never)]
    fn time(&mut self, v: &'v Value, name: &str, ty: TypeId, loc: Loc) -> Option<Out> {
        let Value::Variant { tag, args } = v else { return self.mismatch(v, ty, loc) };
        if tag != name {
            return self.mismatch(v, ty, loc);
        }
        let [text @ Value::String(s)] = args.as_slice() else {
            let message = format!("write {name}(\"…\") with one string");
            return self.error(Code::TypeMismatch, message, loc, self.visible(v, ty));
        };
        // The std/time profile (spec/std/time.md): built-in rules, like the ranges of Int8.
        let mut steps = 1 + characters(text);
        let checked = haus::time::check_counted(name, s, &mut steps);
        self.step(steps)?;
        match checked {
            Ok(()) => Some(Out::SAME),
            // The reason shows the string as messages do (§9): escaped, and shortened if long.
            Err(reason) => {
                self.child(Step::Index(0), |w| w.error(Code::InvalidTime, reason, item_of(loc, 0), Visible::Span))
            }
        }
    }

    /// A record with the type `r`, which is the type `t`: its fields are
    /// looked up, and those of the type that aren't optional counted.
    #[inline(never)]
    fn record(&mut self, fields: &'v [(String, Value)], r: &Record, t: TypeId, loc: Loc) -> Option<Out> {
        let start = self.places.len();
        let (mut required, mut next) = (0, 0);
        for (k, _) in fields {
            let place = r.position(k, next, &self.schema.names);
            next = place.map_or(next, |i| i + 1);
            required += usize::from(place.is_some_and(|i| !r.fields[i].optional));
            self.places.push(place.map_or(NOT_LISTED, |i| i as u32));
        }
        let all = required == r.required() || self.missing_fields(r, t, start, loc);
        let out = self.fields(fields, r, start, loc);
        self.places.truncate(start);
        out.filter(|_| all)
    }

    /// [`Walker::record`], the places of its fields from `start` on.
    fn fields(&mut self, fields: &'v [(String, Value)], r: &Record, start: usize, loc: Loc) -> Option<Out> {
        let mut ok = true;
        let mut out = Parts::of(fields);
        // The fields the value doesn't have, for "did you mean": found at the first that isn't listed.
        let mut unused = None;
        for (i, field) in fields.iter().enumerate() {
            if self.stopped() {
                return None;
            }
            let (key, x) = field;
            let at = field_of(loc, i);
            let Some(f) = r.fields.get(self.places[start + i] as usize) else {
                if !(self.decoding() && !r.closed) {
                    ok &= self.unlisted_field(key, r, start, &mut unused, at_key(at, loc));
                }
                if self.building() {
                    out.copied();
                }
                continue;
            };
            if let Some(d) = &f.deprecated {
                self.deprecated_field(key, d, at_key(at, loc));
            }
            match self.child(Step::field(key), |w| w.value(x, f.ty, at.map(|(_, n)| n))) {
                Some(decoded) => out.push(field, decoded, |x| (key.clone(), x)),
                None => ok = false,
            }
        }
        ok.then(|| out.out(record))
    }

    /// Which of the fields of `r` the record at `start` has.
    fn present(&self, r: &Record, start: usize) -> Vec<bool> {
        let mut present = vec![false; r.fields.len()];
        self.places[start..].iter().filter(|&&p| p != NOT_LISTED).for_each(|&p| present[p as usize] = true);
        present
    }

    /// Each required field missing from the record at `start` is an error of
    /// its own, all at the record (spec §14, "Every error"). There is one:
    /// that isn't fine.
    #[cold]
    #[inline(never)]
    fn missing_fields(&mut self, r: &Record, t: TypeId, start: usize, loc: Loc) -> bool {
        let present = self.present(r, start);
        let visible = if self.schema.secrets().below(t) { Visible::Nothing } else { Visible::Span };
        for (f, present) in r.fields.iter().zip(present) {
            if self.stopped() {
                break;
            }
            if !present && !f.optional {
                let at = At(loc.map(|n| n.start..n.start + 1), visible);
                self.report(Code::MissingField, format!("missing field {}", quote_key(&f.key)), at);
            }
        }
        false
    }

    /// The hint for the deprecated field `key`, at the field's value, as `unlisted-field` is (spec §14).
    #[inline(never)]
    fn deprecated_field(&mut self, key: &'v str, d: &Deprecation, at: At) {
        self.path.push(Step::field(key));
        self.hint(Code::Deprecated, at, |_| d.note(&quote_key(key)));
        self.path.pop();
    }

    /// The field `key`, which the type of the record at `start` doesn't
    /// list: an error in a closed record, else a hint. Whether it is allowed.
    #[inline(never)]
    fn unlisted_field<'r>(
        &mut self,
        key: &'v str,
        r: &'r Record,
        start: usize,
        unused: &mut Option<Vec<&'r str>>,
        at: At,
    ) -> bool {
        // What the type lists and the value doesn't have, where a suggestion is shown.
        let mut suggested = |w: &Self| {
            let unused = unused.get_or_insert_with(|| match r.fields.len() <= MAX_SUGGESTIONS {
                true => r.fields.iter().zip(w.present(r, start)).filter(|(_, p)| !p).map(|(f, _)| &*f.key).collect(),
                false => vec![],
            });
            suggest(key, unused.iter().copied())
        };
        self.path.push(Step::field(key));
        if r.closed {
            let suggested = if self.in_secrets > 0 { String::new() } else { suggested(self) };
            let message = format!("{} is not a field of this closed record.{suggested}", quote_key(key));
            self.report(Code::UnknownField, message, at);
        } else {
            self.hint(Code::UnlistedField, at, |w| {
                format!("{} is not in the schema; a reader ignores it.{}", quote_key(key), suggested(w))
            });
        }
        self.path.pop();
        !r.closed
    }

    /// The variant `v`, whose `tag` isn't a case of `var`, the type `ty`:
    /// kept as an unknown value if `var` is open (with a hint when checking),
    /// else an error. Where a case holds a `Secret`, the tag isn't shown, nor
    /// that it is like one of the cases': it may be the secret, written
    /// without its case (`Hunter2` for `Key("Hunter2")`).
    #[inline(never)]
    fn unlisted_tag(&mut self, v: &Value, tag: &Tag, var: &Variant, ty: TypeId, loc: Loc) -> Option<Out> {
        let secret = self.schema.secrets().below(ty);
        let shown = || if secret { "this tag".to_owned() } else { crate::quote(tag) };
        let suggested = || match secret || var.cases.len() > MAX_SUGGESTIONS {
            true => String::new(),
            false => suggest(tag, var.cases.iter().map(|c| &*c.tag)),
        };
        let at = At(at_tag(loc).0, if secret { Visible::Nothing } else { Visible::Span });
        if var.open {
            // `< >` lists no tags: any tag is meant, so there is nothing to hint.
            if !var.cases.is_empty() {
                self.hint(Code::UnlistedTag, at, |_| {
                    format!("{} is not in the schema; a reader keeps it as an unknown value.{}", shown(), suggested())
                });
            }
            return self.raw(v, loc);
        }
        let suggested = if self.in_secrets > 0 { String::new() } else { suggested() };
        let message = format!("{} is not allowed here: expected {}.{suggested}", shown(), tags(var));
        self.report(Code::UnknownTag, message, at);
        None
    }

    /// A value whose tag is that of `case`.
    #[inline(never)]
    fn case(&mut self, tag: &Tag, args: &'v [Value], case: &Case, loc: Loc) -> Option<Out> {
        if let Some(d) = &case.deprecated {
            self.deprecated_tag(tag, d, loc);
        }
        match &case.payload {
            Payload::None if args.is_empty() => Some(Out::SAME),
            Payload::Positional(items) if items.len() == args.len() => {
                self.items(args, items.iter().copied(), loc).map(|parts| parts.out(|xs| variant(tag, xs)))
            }
            Payload::None | Payload::Positional(_) => self.wrong_count(tag, args, case, loc),
            // The record is at the variant's level and place.
            Payload::Record(ty) => match args {
                [x @ Value::Record(_)] => self.value(x, *ty, item_of(loc, 0)).map(|decoded| tagged(tag, decoded)),
                // Anything else, `Circle(1.5)` too, is the wrong payload (spec §15).
                _ => self.not_one_record(tag, args, case, loc),
            },
        }
    }

    #[inline(never)]
    fn deprecated_tag(&mut self, tag: &Tag, d: &Deprecation, loc: Loc) {
        self.hint(Code::Deprecated, at_tag(loc), |_| d.note(&crate::quote(tag)));
    }

    /// A record case's payload that isn't one record: the wrong payload (spec §15).
    #[inline(never)]
    fn not_one_record(&mut self, tag: &str, args: &[Value], case: &Case, loc: Loc) -> Option<Out> {
        let fix = self.payload_fix(tag, &case.payload);
        let got = match args {
            [] => "no payload".to_owned(),
            // It has no type here.
            [x] if self.guarded() => kind(x).into(),
            [x] => found(x),
            _ => format!("{} arguments", args.len()),
        };
        let message = format!("{} takes one argument, a record; found {got}", crate::quote(tag));
        self.wrong_payload(message, fix, args, loc)
    }

    /// `args`, of a case with no payload or a positional one, are too many or too few.
    #[inline(never)]
    fn wrong_count(&mut self, tag: &Tag, args: &[Value], case: &Case, loc: Loc) -> Option<Out> {
        let shown = crate::quote(tag);
        let message = match &case.payload {
            Payload::Positional(items) => {
                let n = items.len();
                let s = if n == 1 { "" } else { "s" };
                format!("{shown} takes {n} argument{s} ({}), found {}", self.described(items), args.len())
            }
            _ => format!("{shown} takes no payload"),
        };
        let fix = self.payload_fix(tag, &case.payload);
        self.wrong_payload(message, fix, args, loc)
    }
}

/// So many arguments or fields of a type a message names, at most (spec §9, item 2).
const SHOWN: usize = 6;

/// Where an issue is, and what may be shown of it (a schema without secrets shows its line).
struct At(Option<Range<usize>>, Visible);

/// Whether a value has values inside it: an array, a record, or a variant
/// with a payload.
fn is_container(v: &Value) -> bool {
    match v {
        Value::Array(_) | Value::Record(_) => true,
        Value::Variant { args, .. } => !args.is_empty(),
        _ => false,
    }
}

/// One step into a value, borrowing its key: a [`Segment`] once an issue has it.
#[derive(Debug)]
enum Step<'v> {
    /// The key, and the copy of it that the issues below it share.
    Field(&'v str, OnceCell<Arc<str>>),
    Index(usize),
}

impl<'v> Step<'v> {
    fn field(key: &'v str) -> Step<'v> {
        Step::Field(key, OnceCell::new())
    }

    fn segment(&self) -> Segment {
        match self {
            Step::Field(k, shared) => Segment::Field(shared.get_or_init(|| Arc::from(*k)).clone()),
            Step::Index(i) => Segment::Index(*i),
        }
    }
}

trait FloatLike {
    fn finite(&self) -> bool;
}
impl FloatLike for f64 {
    fn finite(&self) -> bool {
        self.is_finite()
    }
}
impl FloatLike for f32 {
    fn finite(&self) -> bool {
        self.is_finite()
    }
}

/// `v` isn't one of the cases of a closed variant with `tags` (`Bool`,
/// `Maybe`): an unknown tag, a known tag with the wrong payload, or not a
/// variant at all (spec §17).
fn not_case(v: &Value, tags: &[&str]) -> Code {
    match v {
        Value::Variant { tag, .. } if tags.contains(&tag.as_str()) => Code::WrongPayload,
        Value::Variant { .. } => Code::UnknownTag,
        _ => Code::TypeMismatch,
    }
}

fn span(loc: Loc) -> Option<Range<usize>> {
    loc.map(|n| n.start..n.end)
}

/// At a variant's tag: a name, as the keys of a path are.
fn at_tag(loc: Loc) -> At {
    At(loc.map(|n| n.start..n.tag_end), Visible::Span)
}

fn item_of<'n>(loc: Loc<'n>, i: usize) -> Loc<'n> {
    loc.and_then(|n| n.item(i))
}

fn field_of<'n>(loc: Loc<'n>, i: usize) -> Option<&'n ((usize, usize), Node)> {
    loc.and_then(|n| n.field(i))
}

/// At a record field's key (`at`, [`field_of`]), else at the record.
fn at_key(at: Option<&((usize, usize), Node)>, loc: Loc) -> At {
    match at {
        Some(((s, e), _)) => At(Some(*s..*e), Visible::Span),
        None => At(span(loc), Visible::Nothing),
    }
}

/// The range of an integer type.
fn range(b: Builtin) -> Option<(i128, i128)> {
    Some(match b {
        Builtin::Int8 => (i8::MIN.into(), i8::MAX.into()),
        Builtin::Int16 => (i16::MIN.into(), i16::MAX.into()),
        Builtin::Int32 => (i32::MIN.into(), i32::MAX.into()),
        Builtin::Int64 => (i64::MIN.into(), i64::MAX.into()),
        Builtin::UInt8 => (0, u8::MAX.into()),
        Builtin::UInt16 => (0, u16::MAX.into()),
        Builtin::UInt32 => (0, u32::MAX.into()),
        Builtin::UInt64 => (0, u64::MAX.into()),
        _ => return None,
    })
}

/// The digits of a whole number literal (`-12`, `0`), or None (`1.5`, `1e3`).
/// `-0` is 0 (spec §15).
fn whole(text: &str) -> Option<&str> {
    let digits = text.strip_prefix('-').unwrap_or(text);
    let is_whole = !digits.is_empty() && digits.bytes().all(|c| c.is_ascii_digit());
    is_whole.then_some(if digits.bytes().all(|c| c == b'0') { "0" } else { text })
}

/// How many significant decimal digits every float of the type `b` keeps.
fn digits(b: Builtin) -> usize {
    (if b == Builtin::Float64 { f64::DIGITS } else { f32::DIGITS }) as usize
}

/// Whether the number literal `text` is the one spelling (spec §15) of the
/// float it reads as, for a float type whose values keep `digits`
/// significant decimal digits (15 for Float64, 6 for Float32): a decimal
/// without exponent, `-?(0|[1-9][0-9]*)(.[0-9]*[1-9])?`, with at most
/// `digits` significant digits and at most five zeros after `0.`. No other
/// decimal of as few digits reads as the same float (two decimals of
/// `digits` digits never do), so these are its shortest digits, and
/// JavaScript's layout writes them as they are here.
fn spelled(text: &str, digits: usize) -> bool {
    let unsigned = text.strip_prefix('-').unwrap_or(text);
    let (int, fraction) = unsigned.split_once('.').unwrap_or((unsigned, ""));
    let int_ok = int == "0" || (int.starts_with(|c: char| ('1'..='9').contains(&c)) && is_digits(int));
    let fraction_ok =
        (fraction.is_empty() && !unsigned.ends_with('.')) || (is_digits(fraction) && !fraction.ends_with('0'));
    let significant = match int {
        "0" => {
            let zeros = fraction.len() - fraction.trim_start_matches('0').len();
            if zeros > 5 {
                return false;
            }
            fraction.len() - zeros
        }
        _ => int.len() + fraction.len(),
    };
    int_ok && fraction_ok && significant <= digits
}

fn is_digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|c| c.is_ascii_digit())
}

/// A short description of a value, for messages.
fn found(v: &Value) -> String {
    match v {
        Value::String(s) if s.chars().nth(20).is_some() => "a string".into(),
        Value::String(s) => format!("the string {}", crate::quote_string(s)),
        Value::Number(n) => format!("the number {}", crate::quote(n)),
        Value::Bytes(_) => "bytes".into(),
        Value::Array(_) => "an array".into(),
        Value::Record(_) => "a record".into(),
        Value::Variant { tag, .. } => format!("the tag {}", crate::quote(tag)),
    }
}

/// What a value is, for messages, without anything it says.
fn kind(v: &Value) -> &'static str {
    match v {
        Value::String(_) => "a string",
        Value::Number(_) => "a number",
        Value::Bytes(_) => "bytes",
        Value::Array(_) => "an array",
        Value::Record(_) => "a record",
        Value::Variant { .. } => "a tag",
    }
}

/// A key as written, for a message: bare if it can be, else quoted; at most
/// 40 characters as shown, a cut marked with `…`, and escaped (spec §9, item
/// 2). Reads no more of it than is shown.
fn quote_key(k: &str) -> String {
    let bare = k.starts_with(|c: char| c.is_ascii_lowercase() || c == '_')
        && k.bytes().take(41).all(|c| c.is_ascii_alphanumeric() || c == b'_');
    if bare { crate::quote(k) } else { crate::quote_string(k) }
}

/// The most characters of a word "did you mean" looks at.
const MAX_WORD: usize = 64;

/// The characters of `word` in lowercase, for "did you mean", in `out`; None
/// for one with more than [`MAX_WORD`], found without reading on: a key of
/// the data may have millions.
fn lowercase<'a>(word: &str, out: &'a mut [char; MAX_WORD]) -> Option<&'a [char]> {
    if word.is_ascii() && word.len() <= MAX_WORD {
        out.iter_mut().zip(word.bytes()).for_each(|(c, b)| *c = b.to_ascii_lowercase().into());
        return Some(&out[..word.len()]);
    }
    let mut n = 0;
    for c in word.chars().flat_map(char::to_lowercase) {
        *out.get_mut(n)? = c;
        n += 1;
    }
    Some(&out[..n])
}

/// Edit distance up to 2, for "did you mean"; 3 for words further apart. A
/// few steps for each character: only what is at most two places off the
/// diagonal can be within two edits.
fn distance(a: &[char], b: &[char]) -> usize {
    const FAR: usize = 3;
    if a.len().abs_diff(b.len()) >= FAR {
        return FAR;
    }
    // Of a row `i`, the distances at the columns `i - 3 ..= i + 3`; those at its ends stay far.
    let mut row = [FAR, FAR, FAR, 0, 1, 2, FAR];
    for (i, x) in (1..).zip(a) {
        let mut next = [FAR; 2 * FAR + 1];
        // The column `j` is `i + k - 3`; in the row before, it stands one place further.
        if let Some(k) = FAR.checked_sub(i).filter(|&k| k > 0) {
            next[k] = i;
        }
        for k in (FAR + 1).saturating_sub(i).max(1)..(FAR + b.len() + 1).saturating_sub(i).min(2 * FAR) {
            let changed = row[k] + usize::from(*x != b[i + k - FAR - 1]);
            next[k] = changed.min(row[k + 1] + 1).min(next[k - 1] + 1).min(FAR);
        }
        if next == [FAR; 2 * FAR + 1] {
            return FAR;
        }
        row = next;
    }
    row[FAR + b.len() - a.len()]
}

/// ` Did you mean quantity?`, for the closest candidate within two edits; or nothing.
fn suggest<'a>(word: &str, candidates: impl Iterator<Item = &'a str>) -> String {
    let (mut of_word, mut of_name) = ([' '; MAX_WORD], [' '; MAX_WORD]);
    let Some(word) = lowercase(word, &mut of_word) else { return String::new() };
    let mut best: Option<(&str, usize)> = None;
    for c in candidates {
        let d = lowercase(c, &mut of_name).map_or(3, |c| distance(word, c));
        if d < best.map_or(3, |(_, b)| b) {
            best = Some((c, d));
        }
    }
    best.map_or(String::new(), |(c, _)| format!(" Did you mean {}?", crate::quote(c)))
}

#[cfg(test)]
mod tests {
    use super::{distance, spelled, suggest};
    use haus::{Encode, EncodeError, Value};

    /// Decimals of up to 17 digits before the point and 19 after, from a
    /// fixed sequence (xorshift), with many zeros and nines.
    fn literals() -> impl Iterator<Item = String> {
        let mut state = 0x2545_f491_4f6c_dd1d_u64;
        let mut next = move |n: u64| {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            state % n
        };
        let digits = |next: &mut dyn FnMut(u64) -> u64, n: u64| -> String {
            (0..n)
                .map(|_| match next(4) {
                    0 => '0',
                    1 => '9',
                    _ => char::from(b'0' + next(10) as u8),
                })
                .collect()
        };
        std::iter::repeat_with(move || {
            let n = next(18);
            let int = digits(&mut next, n);
            let int = match int.trim_start_matches('0') {
                "" => "0",
                d => d,
            }
            .to_owned();
            let n = next(20);
            let fraction = digits(&mut next, n);
            let sign = if next(3) == 0 { "-" } else { "" };
            match fraction.is_empty() {
                true => format!("{sign}{int}"),
                false => format!("{sign}{int}.{fraction}"),
            }
        })
    }

    /// [`distance`] beside every cell of the table worked out, for words of a few letters.
    #[test]
    fn distances_up_to_two() {
        let full = |a: &[char], b: &[char]| {
            let mut row: Vec<usize> = (0..=b.len()).collect();
            for i in 1..=a.len() {
                let mut next = vec![i];
                for j in 1..=b.len() {
                    let changed = row[j - 1] + usize::from(a[i - 1] != b[j - 1]);
                    next.push(changed.min(row[j] + 1).min(next[j - 1] + 1));
                }
                row = next;
            }
            row[b.len()].min(3)
        };
        let mut state = 0x2545_f491_4f6c_dd1du64;
        let mut word = || -> Vec<char> {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            (0..state % 9).map(|i| char::from(b'a' + (state >> (8 + 2 * i) & 1) as u8)).collect()
        };
        let mut near = 0;
        for _ in 0..200_000 {
            let (a, b) = (word(), word());
            assert_eq!(distance(&a, &b), full(&a, &b), "{a:?} {b:?}");
            near += usize::from(distance(&a, &b) < 3);
        }
        assert!(near > 50_000, "{near}");
        assert_eq!(suggest("Quantiy", ["price", "quantity"].into_iter()), " Did you mean quantity?");
        assert_eq!(suggest(&"a".repeat(65), ["a"].into_iter()), "");
    }

    /// The literals `spelled` takes are what reading and writing the float gives.
    #[test]
    fn spelled_floats_are_written_as_they_are() {
        let written = |v: Result<Value, EncodeError>| v.ok().map(|v| haus::canonical(&v));
        let (mut f64s, mut f32s) = (0, 0);
        for text in literals().take(400_000) {
            if spelled(&text, 15) {
                assert_eq!(written(text.parse::<f64>().unwrap().encode()), Some(text.clone()), "Float64 {text}");
                f64s += 1;
            }
            if spelled(&text, 6) {
                assert_eq!(written(text.parse::<f32>().unwrap().encode()), Some(text.clone()), "Float32 {text}");
                f32s += 1;
            }
        }
        assert!(f64s > 20_000 && f32s > 5_000, "{f64s} {f32s}");
        for text in ["0", "-0", "0.5", "-61.68", "0.000001", "123456789012345", "999999"] {
            assert!(spelled(text, 15), "{text}");
        }
        for text in ["1.0", "0.0000001", "1234567890123456", "01", "1e5", "0.", ".5", "-", ""] {
            assert!(!spelled(text, 15), "{text}");
        }
    }
}
