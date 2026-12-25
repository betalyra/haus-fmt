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
//! Decoding is linear in the input whatever the schema (spec §9.8): a
//! variant's case is one lookup, the nesting depth is limited, and the work
//! is limited to 16 steps per value of the input. A problem inside a
//! `Secret` is reported as one error at the secret, with its type and never
//! its value, a key or a tag of it.

use crate::decoded::{Decoded, hide};
use crate::locate::{Node, locate, positions};
use crate::resolve::{Schema, TypeRule, tags};
use crate::secrets::Visible;
use crate::types::{Builtin, Case, Deprecation, Payload, Record, Type, Variant};
use haus::stream::{Options as StreamOptions, Reader};
use haus::{Encode, EncodeError, Encoder, ErrorCode as Code, Limits, Number, SyntaxError, Tag, Value};
use std::borrow::Cow;
use std::ops::Range;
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
const STEPS_PER_VALUE: usize = 16;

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
    /// The limits the value is checked against.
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
    /// A record field or map key: `.price`, `["pt-BR"]`.
    Field(String),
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
    /// Where in the value: field names and indexes, outermost first.
    pub path: Vec<Segment>,
    /// Byte offsets in the data text, end exclusive, when checked from text.
    pub span: Option<Range<usize>>,
    /// Where `span` starts.
    pub position: Option<Position>,
    visible: Visible,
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
    Rule { type_id: String },
}

impl Issue {
    fn new(severity: Severity, code: Code, message: String, path: Vec<Segment>) -> Issue {
        Issue { severity, code, message, path, span: None, position: None, visible: Visible::Nothing, more: None }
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
    pub fn to_json(&self) -> String {
        let rejection = self.rejection();
        haus::ErrorJson {
            code: self.code,
            message: &self.message,
            position: self.position.map(|p| (p.line, p.column)),
            path: Some(&self.path_string()),
            expected: None,
            found: None,
            hint: self.hint(),
            type_id: rejection.map(haus::Rejection::type_id),
        }
        .write()
    }

    /// The path as `$.items[2].price` (spec §15): a key that isn't an
    /// identifier as a canonical haus string (spec §12), `$.m["pt-BR"]`.
    pub fn path_string(&self) -> String {
        let mut out = String::from("$");
        for s in &self.path {
            match s {
                Segment::Index(i) => out.push_str(&format!("[{i}]")),
                Segment::Field(k) if is_word(k) => out.push_str(&format!(".{k}")),
                Segment::Field(k) => out.push_str(&haus::Segment::Field(k.clone()).to_string()),
            }
        }
        out
    }
}

impl Issue {
    /// The place in the value as a tool shows it to a person or writes it
    /// out (spec §14, "Showing issues", schema.check.shown-paths): each key
    /// escaped and at most 40 characters as shown, a cut marked with `…`
    /// (`$.kkkk…[0]`). [`Issue::path`] itself is whole.
    pub fn shown_path(&self) -> String {
        let mut out = String::from("$");
        for s in &self.path {
            match s {
                Segment::Index(i) => {
                    out.push('[');
                    out.push_str(&i.to_string());
                    out.push(']');
                }
                Segment::Field(k) if is_word(k) => {
                    out.push('.');
                    out.push_str(&crate::quote(k));
                }
                Segment::Field(k) => {
                    // 41 characters decide what 40 show: the rest of a long key isn't looked at.
                    let head: String = k.chars().take(41).collect();
                    out.push_str("[\"");
                    out.push_str(&crate::quote(&head.replace('\\', "\\\\").replace('"', "\\\"")));
                    out.push_str("\"]");
                }
            }
        }
        out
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
        self.decode_type(&item.body, value, limits)
    }

    /// Decode `value` with any type of this schema (such as the body of an
    /// instance of a generic type).
    pub fn decode_type(&self, ty: &Type, value: &Value, limits: &Limits) -> Result<Decoded, Issue> {
        let mut w = Walker::new(self, ty, *limits, Mode::Decode, None);
        w.budget(std::slice::from_ref(value)).map_err(Issue::error)?;
        match w.value(value, ty, None) {
            Some(out) if w.issues.is_empty() => Ok(hide(out, &w.secrets)),
            _ => Err(w
                .issues
                .into_iter()
                .next()
                .unwrap_or_else(|| Issue::error((Code::TypeMismatch, "not a valid value".into())))),
        }
    }

    /// Encode a decoded value with the type `name` (spec §15): the value a
    /// writer writes. A secret in it is refused (`cannot-encode`, at the
    /// secret, spec §15 "Encoding a secret"): see [`Schema::encode_with`].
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
        if let (false, Some(path)) = (options.reveal_secrets, value.secret_path()) {
            let message = "a Secret is not written unless secrets are revealed (EncodeOptions::reveal_secrets)";
            return Err(Issue::new(Severity::Error, Code::CannotEncode, message.into(), path));
        }
        // A value a rule rejects can't be encoded (spec §15, "Rules").
        let rejected = |e: Issue| match e.rejection() {
            Some(haus::Rejection::Rule { type_id }) => Issue {
                code: Code::CannotEncode,
                message: format!("{} (the rule of {type_id})", e.message),
                more: None,
                ..e.clone()
            },
            _ => e,
        };
        self.decode_with(name, &value.clone().reveal(), &options.limits).map(Decoded::reveal).map_err(rejected)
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
        self.decode_type(&item.body, value, &Limits::default()).map_err(|mut e| {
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
        self.root(name).map_or_else(|_| self.secrets().any(), |root| self.secrets().below(&root.body))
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
    /// which is `bytes` up to the error. The whole text is here, so the
    /// value limit, which bounds what a stream reader holds, doesn't apply
    /// (spec §7).
    fn check_stream_text(&self, body: Cow<'_, Type>, bytes: &[u8], text: &str, options: &CheckOptions) -> CheckReport {
        let mut check = StreamCheck::new(self, body, *options);
        let limits = StreamOptions { limits: options.limits, max_value_length: usize::MAX, require_terminator: false };
        let mut reader = Reader::new(limits);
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
        let mode = if options.first { Mode::First } else { Mode::Check };
        let mut w = Walker::new(self, &root.body, options.limits, mode, nodes);
        let node = |i: usize| nodes.and_then(|n| n.get(i));
        // The node limit applies to each value of a stream on its own, its error at `$[i]` (spec §7, §15).
        let budget = match root.stream {
            true => values
                .iter()
                .enumerate()
                .try_fold(0usize, |steps, (i, v)| match w.budget(std::slice::from_ref(v)) {
                    Ok(()) => Ok(steps.saturating_add(w.max_steps)),
                    Err(e) => Err(Issue {
                        path: vec![Segment::Index(i)],
                        span: node(i).map(|n| n.start..n.end),
                        ..Issue::error(e)
                    }),
                })
                .map(|steps| w.max_steps = steps),
            false => w.budget(values).map_err(Issue::error),
        };
        if let Err(e) = budget {
            return CheckReport { issues: vec![e], ..CheckReport::default() };
        }
        if root.stream {
            for (i, v) in values.iter().enumerate() {
                w.path.push(Step::Index(i));
                w.value(v, &root.body, node(i));
                w.path.pop();
            }
        } else if let [value] = values {
            w.value(value, &root.body, node(0));
        } else {
            return CheckReport { issues: vec![not_one_value(name, values.len(), node(1))], ..CheckReport::default() };
        }
        CheckReport { issues: w.issues, stopped: w.capped, hints_left_out: w.hints_left_out }
    }

    /// What a whole file is checked with: a definition without parameters.
    fn root(&self, name: &str) -> Result<Root<'_>, (Code, String)> {
        let def = self.definition(name).ok_or_else(|| (Code::UnknownType, format!("the schema has no type {name}")))?;
        if !def.params.is_empty() {
            return Err((Code::WrongArity, format!("{name} needs arguments, so it can't describe a whole file")));
        }
        let instance = self.instance(def.template);
        // A type with a rule is decoded as itself, so that its rule is checked
        // (rules.md §9.1); a Stream's values as its item type.
        let body = match !instance.stream && self.has_rule(def.template) {
            true => Cow::Owned(Type::Ref(def.template)),
            false => Cow::Borrowed(&instance.body),
        };
        Ok(Root { stream: instance.stream, body })
    }
}

/// The type a whole file is checked with, and whether it is a stream of them.
struct Root<'s> {
    stream: bool,
    body: Cow<'s, Type>,
}

/// A check of a stream's values one at a time ([`Schema::check_stream`]):
/// each value is checked when it arrives, and the check ends at the cap on
/// errors, or at the first error with [`CheckOptions::first`].
pub struct StreamCheck<'s> {
    schema: &'s Schema,
    body: Cow<'s, Type>,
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
    fn new(schema: &'s Schema, body: Cow<'s, Type>, options: CheckOptions) -> StreamCheck<'s> {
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
        let mut w = Walker::new(self.schema, &self.body, self.options.limits, mode, node.map(std::slice::from_ref));
        (w.errors, w.hints, w.hints_left_out) = (self.errors, self.hints, self.hints_left_out);
        w.path.push(Step::Index(index));
        match w.budget(std::slice::from_ref(value)) {
            Ok(()) => {
                w.value(value, &self.body, node);
            }
            Err((code, message)) => {
                w.fatal::<()>(code, message);
                w.issues.iter_mut().for_each(|i| i.span = i.span.take().or_else(|| span(node)));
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
    let message = format!("expected one value ({name} is not a Stream), found {found}");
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

/// A rule a value is checked by: its type's rule, with the type's id.
struct Ruling<'s>(&'s TypeRule, &'s str);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mode {
    /// Stop at the first error; build the decoded value.
    Decode,
    /// Report every problem and the hints, up to [`MAX_ERRORS`] errors.
    Check,
    /// Check, and stop at the first error, keeping the hints before it.
    First,
}

type Loc<'n> = Option<&'n Node>;

struct Walker<'s, 'v> {
    schema: &'s Schema,
    /// The type of the whole value.
    root: &'s Type,
    limits: Limits,
    mode: Mode,
    issues: Vec<Issue>,
    /// Where the walk is, borrowing the keys of the value: an issue copies it.
    path: Vec<Step<'v>>,
    depth: usize,
    steps: usize,
    max_steps: usize,
    /// The work budget or the depth limit is exceeded: nothing more is checked.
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
    /// Which fields the records being walked have.
    marks: Marks,
    /// When decoding: the paths of the secrets decoded, to hide them in the result.
    secrets: Vec<Vec<Segment>>,
    /// When only checking: how many types with a rule the walk is
    /// inside. Their values are built as decoding builds them, so that a
    /// rule is handed the same value either way (packages.md §6).
    in_rules: usize,
}

/// For the records being walked, innermost last: which of its type's fields
/// each has, and where each of its fields is in the type. A record's marks
/// are on top while its fields are walked, and taken off after.
#[derive(Default)]
struct Marks {
    /// Which of the type's fields the value has, by their place in the type.
    present: Vec<bool>,
    /// The place in the type of each of the value's fields, `NOT_LISTED` for none.
    places: Vec<usize>,
}

/// In [`Marks::places`]: a field the record type doesn't list.
const NOT_LISTED: usize = usize::MAX;

/// Where one record's marks start in [`Marks`].
#[derive(Clone, Copy)]
struct Mark {
    present: usize,
    places: usize,
}

impl Marks {
    /// Marks the fields of a record with type `r`, on top of the others.
    fn push(&mut self, fields: &[(String, Value)], r: &Record) -> Mark {
        let mark = Mark { present: self.present.len(), places: self.places.len() };
        self.present.resize(mark.present + r.fields.len(), false);
        for (k, _) in fields {
            let place = r.position(k);
            if let Some(i) = place {
                self.present[mark.present + i] = true;
            }
            self.places.push(place.unwrap_or(NOT_LISTED));
        }
        mark
    }

    /// Takes the marks of the record at `mark` (the top one) off.
    fn pop(&mut self, mark: Mark) {
        self.present.truncate(mark.present);
        self.places.truncate(mark.places);
    }

    /// Whether the record at `mark` has the field at `i` of its type `r`
    /// (the field its key finds).
    fn has(&self, mark: Mark, r: &Record, i: usize) -> bool {
        self.present[mark.present + r.found(i)]
    }

    /// The place in the type of the record's field at `i`, None if the
    /// type doesn't list it.
    fn place(&self, mark: Mark, i: usize) -> Option<usize> {
        match self.places[mark.places + i] {
            NOT_LISTED => None,
            place => Some(place),
        }
    }
}

/// Nothing: what the walk gives for a value when it only checks.
const NOTHING: Value = Value::Array(haus::List::empty());

// The values decoding gives are made from the parts of the value decoded,
// and are no deeper than it: within the limits every value that exists is.

/// An array of `items`, parts of a value decoded.
fn array(items: Vec<Value>) -> Value {
    Value::array(items).expect("no deeper than the value decoded")
}

/// The variant `tag` with `args`, parts of a value decoded.
fn variant(tag: &haus::Tag, args: Vec<Value>) -> Value {
    Value::variant(tag, args).expect("no deeper than the value decoded")
}

impl<'s, 'v> Walker<'s, 'v> {
    fn new(schema: &'s Schema, root: &'s Type, limits: Limits, mode: Mode, nodes: Option<&[Node]>) -> Walker<'s, 'v> {
        Walker {
            schema,
            root,
            limits,
            mode,
            issues: vec![],
            path: vec![],
            depth: 0,
            steps: 0,
            max_steps: 0,
            fatal: false,
            errors: 0,
            capped: false,
            hints: 0,
            hints_left_out: 0,
            located: nodes.is_some(),
            marks: Marks::default(),
            secrets: vec![],
            in_rules: 0,
        }
    }

    /// Sets the work budget: 16 steps per value of the input, and 1024.
    /// Fails for a value built in code that is deeper than the limit or has
    /// more values than the node limit (`Limits::max_nodes`, 64 Mi by default).
    ///
    /// Counted by going through the containers only. Which error a value
    /// with both problems gets depends on the order values are counted in,
    /// so beyond the node limit they are counted again, one by one, in the
    /// order that decides it ([`Walker::count_all`]).
    fn budget(&mut self, values: &[Value]) -> Result<(), (Code, String)> {
        let max = self.limits.max_depth;
        let mut count = values.len();
        let mut deep = false;
        let mut stack: Vec<(&Value, usize)> = values.iter().filter(|v| is_container(v)).map(|v| (v, 0)).collect();
        while let Some((v, depth)) = stack.pop() {
            deep |= depth >= max;
            let mut inside = |x, depth| {
                count += 1;
                if is_container(x) {
                    stack.push((x, depth));
                }
            };
            match v {
                Value::Array(items) => items.iter().for_each(|x| inside(x, depth + 1)),
                Value::Record(fields) => fields.iter().for_each(|(_, x)| inside(x, depth + 1)),
                // `Tag { … }` is one level, as in the parser; `Tag(a, b)` nests its arguments.
                Value::Variant { args, .. } => match args.as_slice() {
                    [r @ Value::Record(_)] => inside(r, depth),
                    args => args.iter().for_each(|x| inside(x, depth + 1)),
                },
                _ => {}
            }
            if count > self.limits.max_nodes {
                return self.count_all(values);
            }
        }
        if deep {
            return Err((Code::NestingTooDeep, format!("value nested deeper than {max} levels")));
        }
        self.max_steps = STEPS_PER_VALUE.saturating_mul(count).saturating_add(1024);
        Ok(())
    }

    /// [`Walker::budget`] for more values than the node limit: every value counted
    /// on its own, in order, failing at the first problem.
    #[cold]
    fn count_all(&mut self, values: &[Value]) -> Result<(), (Code, String)> {
        let max = self.limits.max_depth;
        let mut count = 0usize;
        let mut stack: Vec<(&Value, usize)> = values.iter().map(|v| (v, 0)).collect();
        while let Some((v, depth)) = stack.pop() {
            count += 1;
            if count > self.limits.max_nodes {
                let max = self.limits.max_nodes;
                return Err((Code::TooManyNodes, format!("value has more than {max} nodes")));
            }
            let container = matches!(v, Value::Array(_) | Value::Record(_))
                || matches!(v, Value::Variant { args, .. } if !args.is_empty());
            if container && depth >= max {
                return Err((Code::NestingTooDeep, format!("value nested deeper than {max} levels")));
            }
            match v {
                Value::Array(items) => stack.extend(items.iter().map(|x| (x, depth + 1))),
                Value::Record(fields) => stack.extend(fields.iter().map(|(_, x)| (x, depth + 1))),
                // `Tag { … }` is one level, as in the parser; `Tag(a, b)` nests its arguments.
                Value::Variant { args, .. } => match args.as_slice() {
                    [r @ Value::Record(_)] => stack.push((r, depth)),
                    args => stack.extend(args.iter().map(|x| (x, depth + 1))),
                },
                _ => {}
            }
        }
        self.max_steps = STEPS_PER_VALUE.saturating_mul(count).saturating_add(1024);
        Ok(())
    }

    fn decoding(&self) -> bool {
        self.mode == Mode::Decode
    }

    /// Whether the walk builds the value decoded: when decoding, and inside
    /// a type with a rule, which is handed that value.
    fn building(&self) -> bool {
        self.decoding() || self.in_rules > 0
    }

    /// Whether to stop: after a fatal error, the first error when decoding
    /// or with [`CheckOptions::first`], or an error past [`MAX_ERRORS`].
    fn stopped(&self) -> bool {
        self.fatal
            || self.capped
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
    fn visible(&self, v: &Value, ty: &Type) -> Visible {
        match is_container(v) || self.schema.secrets().below(ty) {
            true => Visible::Nothing,
            false => Visible::Span,
        }
    }

    /// What `v` is, for the message of an issue in the place of a value of
    /// the type `ty`: without what it says if it may be a secret.
    fn found(&self, v: &Value, ty: &Type) -> String {
        if self.schema.secrets().below(ty) { kind(v).into() } else { found(v) }
    }

    fn report(&mut self, severity: Severity, code: Code, message: String, at: At) {
        self.report_more(severity, code, message, None, at);
    }

    fn report_fix(&mut self, severity: Severity, code: Code, message: String, fix: Option<String>, at: At) {
        self.report_more(severity, code, message, fix.map(More::Fix), at);
    }

    fn report_more(
        &mut self,
        severity: Severity,
        code: Code,
        message: String,
        more: Option<More>,
        At(span, visible): At,
    ) {
        if severity == Severity::Hint && self.decoding() {
            return;
        }
        // Hints past their cap are counted, not reported; they never stop the check (spec §14).
        if severity == Severity::Hint {
            if self.hints >= MAX_HINTS {
                self.hints_left_out += 1;
                return;
            }
            self.hints += 1;
        }
        let error = severity == Severity::Error;
        if error && self.errors >= MAX_ERRORS {
            // One error more than the cap: say that the check stopped (spec §14, "Every error").
            self.capped = true;
        } else {
            self.errors += usize::from(error);
            let span = span.filter(|_| self.located).map(|s| s.start..s.end.max(s.start + 1));
            self.issues.push(Issue {
                span,
                visible: if self.guarded() { visible } else { Visible::Line },
                more: more.map(Box::new),
                ..Issue::new(severity, code, message, self.path.iter().map(Step::segment).collect())
            });
        }
    }

    /// An error at a value that `visible` says what to show of.
    fn error<T>(&mut self, code: Code, message: String, loc: Loc, visible: Visible) -> Option<T> {
        self.report(Severity::Error, code, message, At(span(loc), visible));
        None
    }

    /// A `wrong-payload` error, with a hint that says what `tag` takes. Its
    /// `args` have no type, if there are any.
    fn wrong_payload<T>(&mut self, message: String, fix: String, args: &[Value], loc: Loc) -> Option<T> {
        let visible = if args.is_empty() { Visible::Span } else { Visible::Nothing };
        self.report_fix(Severity::Error, Code::WrongPayload, message, Some(fix), At(span(loc), visible));
        None
    }

    /// What `tag` takes, as a hint: `Point takes 2 arguments (Float64, Float64): write `Point(…, …)`.`
    fn payload_fix(&self, tag: &str, payload: &Payload) -> String {
        match payload {
            Payload::None => format!("{tag} takes no payload: write `{tag}`."),
            Payload::Record(r) => self.record_fix(tag, r),
            Payload::Named(t) => match self.schema.resolve(t) {
                Type::Record(r) => self.record_fix(tag, r),
                _ => self.payload_fix(tag, &Payload::Positional(vec![t.clone()])),
            },
            Payload::Positional(items) => {
                let n = items.len();
                let described: Vec<String> = items.iter().map(|t| self.schema.describe(t)).collect();
                let s = if n == 1 { "" } else { "s" };
                let holes = vec!["…"; n].join(", ");
                format!("{tag} takes {n} argument{s} ({}): write `{tag}({holes})`.", described.join(", "))
            }
        }
    }

    /// What a record case takes, as a hint: `Circle takes one argument, a record { r: Float64 }: …`.
    fn record_fix(&self, tag: &str, r: &Record) -> String {
        let fields: Vec<String> = r
            .fields
            .iter()
            .take(6)
            .map(|f| {
                format!("{}{}: {}", quote_key(&f.key), if f.optional { "?" } else { "" }, self.schema.describe(&f.ty))
            })
            .collect();
        let more = if r.fields.len() > 6 { ", …" } else { "" };
        let record = match fields.is_empty() {
            true => "{}".to_owned(),
            false => format!("{{ {}{more} }}", fields.join(", ")),
        };
        format!("{tag} takes one argument, a record {record}: write `{tag} {{ … }}`.")
    }

    fn fatal<T>(&mut self, code: Code, message: String) -> Option<T> {
        self.report(Severity::Error, code, message, At(None, Visible::Nothing));
        self.fatal = true;
        None
    }

    /// One schema step; fails when the budget is used up.
    fn step(&mut self) -> Option<()> {
        self.steps += 1;
        match self.steps > self.max_steps {
            true => self.fatal(
                Code::StepBudget,
                format!(
                    "decode budget of {} steps exceeded (a schema doing more work than the input justifies)",
                    self.max_steps
                ),
            ),
            false => Some(()),
        }
    }

    /// `f` on a child value at `segment`, one level deeper.
    fn child<T>(&mut self, segment: Step<'v>, f: impl FnOnce(&mut Self) -> Option<T>) -> Option<T> {
        self.path.push(segment);
        let out = match self.depth >= self.limits.max_depth {
            true => self.too_deep(),
            false => {
                self.depth += 1;
                let out = f(self);
                self.depth -= 1;
                out
            }
        };
        self.path.pop();
        out
    }

    /// A child past the depth limit: the walk stops.
    #[inline(never)]
    fn too_deep<T>(&mut self) -> Option<T> {
        let message = format!("nesting deeper than {} levels", self.limits.max_depth);
        self.fatal(Code::NestingTooDeep, message)
    }

    /// What the decoded value keeps of `v`: all of it when it is built.
    fn keep(&self, v: &Value) -> Value {
        match self.building() {
            true => v.clone(),
            false => NOTHING,
        }
    }

    // The walk recurses through `value`, `shape`, `child` and the containers'
    // methods once per level of the value, so these keep their frames small
    // (the depth limit must fit a thread's stack in a debug build too): work
    // done only after a problem, or for a type with a rule, is in
    // methods of its own, and the parts of a container are walked by plain
    // loops, not iterator adapters, whose calls would each add a frame.

    /// `v` with type `ty`: the value decoded (when it is built), or None after a problem.
    fn value(&mut self, v: &'v Value, ty: &Type, loc: Loc) -> Option<Value> {
        if self.stopped() {
            return None;
        }
        self.step()?;
        let schema = self.schema;
        let mut t = ty;
        while let Type::Ref(id) = t {
            if schema.has_rule(*id) {
                return self.with_rules(v, ty, loc);
            }
            t = &schema.instance(*id).body;
        }
        self.shape(v, t, ty, loc)
    }

    /// [`Walker::value`] for a type with rules (spec/rules.md §9, packages.md
    /// §6): the value decoded is built, also when only checking, and handed to
    /// them. A type's rule in the rule language comes before (and instead of)
    /// a rule for it.
    #[inline(never)]
    fn with_rules(&mut self, v: &'v Value, ty: &Type, loc: Loc) -> Option<Value> {
        let schema = self.schema;
        let (mut t, mut rules) = (ty, vec![]);
        while let Type::Ref(id) = t {
            let instance = schema.instance(*id);
            rules.extend(schema.type_rule(*id).map(|rule| Ruling(rule, &instance.id)));
            t = &instance.body;
        }
        self.in_rules += 1;
        let out = self.shape(v, t, ty, loc);
        self.in_rules -= 1;
        self.ruled(&rules, out?, ty, loc)
    }

    /// The rules of the types a value was decoded as, checked on the value
    /// decoded (`out`), after its parts and before any codec, when decoding
    /// and when only checking alike. A value a rule rejects is
    /// `rule-rejected`, at the place of the type, with its id; the message
    /// is the rule's.
    fn ruled(&mut self, rules: &[Ruling], out: Value, ty: &Type, loc: Loc) -> Option<Value> {
        for Ruling(rule, id) in rules {
            if let Err(reason) = rule.program.check(rule.index, &out) {
                let rejected = More::Rule { type_id: (*id).to_owned() };
                // Every part of it has a type.
                let visible = if self.schema.secrets().below(ty) { Visible::Nothing } else { Visible::Span };
                self.report_more(Severity::Error, Code::RuleRejected, reason, Some(rejected), At(span(loc), visible));
                return None;
            }
        }
        Some(out)
    }

    /// `v` with the type `t`, which `ty` stands for (no reference).
    fn shape(&mut self, v: &'v Value, t: &Type, ty: &Type, loc: Loc) -> Option<Value> {
        match t {
            Type::Builtin(b) => self.builtin(v, *b, ty, loc),
            Type::Time(name) => self.time(v, name, ty, loc),
            Type::Array(item) => match v {
                Value::Array(items) => {
                    self.items(items.iter().zip(iter::repeat(&**item)), loc).map(|xs| self.out(|| array(xs)))
                }
                _ => self.mismatch(v, ty, loc),
            },
            Type::Map(value) => match v {
                Value::Record(fields) => self.entries(fields.as_slice(), value, loc),
                _ => self.mismatch(v, ty, loc),
            },
            Type::Maybe(item) => self.maybe(v, item, ty, loc),
            Type::Secret(item) => self.secret(v, item, loc),
            Type::Record(r) => match v {
                Value::Record(fields) => self.record(fields.as_slice(), r, loc),
                _ => self.mismatch(v, ty, loc),
            },
            Type::Variant(var) => self.variant(v, var, ty, loc),
            Type::Param(_) | Type::Ref(_) => Some(self.keep(v)),
        }
    }

    /// The parts of an array or a positional payload, each with its type, at
    /// the indices 0, 1, …: each one is walked, also after a problem in one
    /// before it, and None if any had a problem.
    fn items<'t>(&mut self, parts: impl Iterator<Item = (&'v Value, &'t Type)>, loc: Loc) -> Option<Vec<Value>> {
        let (mut out, mut ok) = (Vec::with_capacity(parts.size_hint().0), true);
        for (i, (x, t)) in parts.enumerate() {
            match self.child(Step::Index(i), |w| w.value(x, t, item_of(loc, i))) {
                Some(x) => out.push(x),
                None => ok = false,
            }
        }
        ok.then_some(out)
    }

    /// A map's entries, each value with the type `value`, walked as [`Walker::items`] walks parts.
    fn entries(&mut self, fields: &'v [(String, Value)], value: &Type, loc: Loc) -> Option<Value> {
        let (mut out, mut ok) = (Vec::with_capacity(fields.len()), true);
        for (i, (k, x)) in fields.iter().enumerate() {
            let at = field_of(loc, i).map(|(_, n)| n);
            match self.child(Step::Field(k), |w| w.value(x, value, at)) {
                Some(x) => out.push((k.clone(), x)),
                None => ok = false,
            }
        }
        ok.then(|| self.out(|| Value::Record(unique(out))))
    }

    /// `v` with the type `ty`, `Maybe item`.
    fn maybe(&mut self, v: &'v Value, item: &Type, ty: &Type, loc: Loc) -> Option<Value> {
        match v {
            Value::Variant { tag, args } if tag == "None" && args.is_empty() => Some(self.keep(v)),
            Value::Variant { tag, args } if tag == "Some" && args.len() == 1 => {
                let x = self.child(Step::Index(0), |w| w.value(&args[0], item, item_of(loc, 0)))?;
                Some(self.out(|| variant(tag, vec![x])))
            }
            _ => self.not_maybe(v, item, ty, loc),
        }
    }

    /// `v` with the type `ty`, `Maybe item`, isn't `None` or `Some(…)`.
    #[inline(never)]
    fn not_maybe(&mut self, v: &Value, item: &Type, ty: &Type, loc: Loc) -> Option<Value> {
        // `Some` and `None` themselves are no secret.
        let named = matches!(v, Value::Variant { tag, .. } if tag == "None" || tag == "Some");
        let found = if named { found(v) } else { self.found(v, ty) };
        let message = format!("expected None or Some(…) ({}), found {found}", self.schema.describe(ty));
        let fix = match v {
            Value::Variant { tag, .. } if tag == "None" => Some(self.payload_fix(tag, &Payload::None)),
            Value::Variant { tag, .. } if tag == "Some" => {
                Some(self.payload_fix(tag, &Payload::Positional(vec![item.clone()])))
            }
            _ => None,
        };
        let at = At(span(loc), self.visible(v, ty));
        self.report_fix(Severity::Error, not_case(v, &["None", "Some"]), message, fix, at);
        None
    }

    /// The decoded value made by `f`, when it is built.
    fn out(&self, f: impl FnOnce() -> Value) -> Value {
        match self.building() {
            true => f(),
            false => NOTHING,
        }
    }

    fn mismatch<T>(&mut self, v: &Value, ty: &Type, loc: Loc) -> Option<T> {
        self.mismatch_as(Code::TypeMismatch, v, ty, loc)
    }

    fn mismatch_as<T>(&mut self, code: Code, v: &Value, ty: &Type, loc: Loc) -> Option<T> {
        let message = format!("expected {}, found {}", self.schema.describe(ty), self.found(v, ty));
        self.error(code, message, loc, self.visible(v, ty))
    }

    /// Check what's inside, then replace whatever was found there (messages
    /// quote values, keys and tags of the data, and paths may name keys) by
    /// one error at the secret, with its type only. When decoding, the
    /// secret's place is kept, so that the result hides it ([`Decoded`]).
    fn secret(&mut self, v: &'v Value, item: &Type, loc: Loc) -> Option<Value> {
        let before = self.issues.len();
        let out = self.value(v, item, loc);
        let inside: Vec<Issue> = self.issues.drain(before..).collect();
        let errors = inside.iter().filter(|i| i.severity == Severity::Error).count();
        self.errors -= errors;
        if errors > 0 {
            let message = format!("expected {} (a Secret: the value is not shown)", self.schema.describe(item));
            return self.error(Code::InvalidSecret, message, loc, Visible::Nothing);
        }
        if self.decoding() && out.is_some() {
            self.secrets.push(self.path.iter().map(Step::segment).collect());
        }
        out
    }

    fn builtin(&mut self, v: &Value, b: Builtin, ty: &Type, loc: Loc) -> Option<Value> {
        let name = b.name();
        match (b, v) {
            (Builtin::Any, _) => self.raw(v, loc),
            (Builtin::String, Value::String(_)) | (Builtin::Bytes, Value::Bytes(_)) => Some(self.keep(v)),
            (Builtin::Bool, Value::Variant { tag, args }) if args.is_empty() && (tag == "True" || tag == "False") => {
                Some(self.keep(v))
            }
            (Builtin::Float32 | Builtin::Float64, Value::Variant { tag, args })
                if args.is_empty() && matches!(tag.as_str(), "NaN" | "Infinity" | "NegInfinity") =>
            {
                Some(self.keep(v))
            }
            (Builtin::Bool, Value::Variant { tag, args }) if tag == "True" || tag == "False" => {
                let message = format!("expected {}, found {}", self.schema.describe(ty), found(v));
                let fix = self.payload_fix(tag, &Payload::None);
                self.wrong_payload(message, fix, args, loc)
            }
            (Builtin::Bool, Value::Variant { .. }) => self.mismatch_as(not_case(v, &["True", "False"]), v, ty, loc),
            (Builtin::Float64 | Builtin::Float32, Value::Number(text)) if self.spelled(b, text) => {
                Some(self.out(|| Value::Number(text.clone())))
            }
            (Builtin::Float64, Value::Number(text)) => self.float(text.parse::<f64>(), text, name, v, ty, loc),
            (Builtin::Float32, Value::Number(text)) => self.float(text.parse::<f32>(), text, name, v, ty, loc),
            (Builtin::Decimal, Value::Number(text)) => match Encoder::new(&self.limits).number(text) {
                Ok(n) => Some(self.out(|| n)),
                Err(_) => self.mismatch(v, ty, loc),
            },
            (Builtin::Int, Value::Number(text)) => match whole(text) {
                Some(n) => Some(self.out(|| Value::Number(integer(text, n)))),
                None => self.not_whole(name, text, loc),
            },
            (_, Value::Number(text)) if range(b).is_some() => {
                let Some(n) = whole(text) else {
                    return self.not_whole(name, text, loc);
                };
                let (min, max) = range(b).unwrap_or((0, 0));
                match n.parse::<i128>() {
                    Ok(x) if (min..=max).contains(&x) => Some(self.out(|| Value::Number(integer(text, n)))),
                    _ => {
                        let message = format!("{} is out of range for {name} ({min} to {max})", short(text));
                        self.error(Code::OutOfRange, message, loc, Visible::Span)
                    }
                }
            }
            _ => self.mismatch(v, ty, loc),
        }
    }

    fn not_whole<T>(&mut self, name: &str, text: &str, loc: Loc) -> Option<T> {
        let message = format!("expected a whole number ({name}), found {}", short(text));
        self.error(Code::NotAnInteger, message, loc, Visible::Span)
    }

    /// Whether `text` is already the one spelling (spec §15) of the float of
    /// type `b` it reads as, within the number limit: then it is decoded as
    /// it is, without reading and writing the float (see [`spelled`]).
    fn spelled(&self, b: Builtin, text: &str) -> bool {
        let digits = if b == Builtin::Float64 { f64::DIGITS } else { f32::DIGITS };
        text.len() <= self.limits.max_number_length && spelled(text, digits as usize)
    }

    /// A float: the nearest value of the type, written in its one spelling (spec §15).
    fn float<F: Encode + FloatLike>(
        &mut self,
        parsed: Result<F, std::num::ParseFloatError>,
        text: &str,
        name: &str,
        v: &Value,
        ty: &Type,
        loc: Loc,
    ) -> Option<Value> {
        match parsed {
            Ok(x) if x.finite() => match self.building() {
                true => match x.encode_with(Encoder::new(&self.limits)) {
                    Ok(out) => Some(out),
                    Err(e) => self.encode_error(e, loc),
                },
                false => Some(NOTHING),
            },
            Ok(_) => {
                self.error(Code::OutOfRange, format!("{} is too large for {name}", short(text)), loc, Visible::Span)
            }
            Err(_) => self.mismatch(v, ty, loc),
        }
    }

    /// A raw value kept as it is (an `Any`, an unknown tag): one a writer
    /// takes, within the limits (spec §9.8).
    fn raw(&mut self, v: &Value, loc: Loc) -> Option<Value> {
        match Encoder::new(&self.limits).check(v) {
            Ok(()) => Some(self.keep(v)),
            Err(e) => self.encode_error(e, loc),
        }
    }

    /// A value a writer doesn't take: the writer's error, a decoding error
    /// here (what a writer can't encode is of the wrong type for a reader).
    fn encode_error<T>(&mut self, e: EncodeError, loc: Loc) -> Option<T> {
        let code = if e.code == Code::CannotEncode { Code::TypeMismatch } else { e.code };
        self.error(code, e.to_string(), loc, Visible::Nothing)
    }

    fn time(&mut self, v: &Value, name: &str, ty: &Type, loc: Loc) -> Option<Value> {
        let Value::Variant { tag, args } = v else { return self.mismatch(v, ty, loc) };
        if tag != name {
            return self.mismatch(v, ty, loc);
        }
        let [Value::String(s)] = args.as_slice() else {
            let message = format!("write {name}(\"…\") with one string");
            return self.error(Code::TypeMismatch, message, loc, self.visible(v, ty));
        };
        // The std/time profile (spec/std/time.md): built-in rules, like the ranges of Int8.
        match haus::time::check(name, s) {
            Ok(()) => Some(self.keep(v)),
            Err(reason) => {
                // The reason shows the string as messages do (§9): escaped, and shortened if long.
                self.child(Step::Index(0), |w| {
                    w.error::<Value>(Code::InvalidTime, reason, item_of(loc, 0), Visible::Span)
                });
                None
            }
        }
    }

    fn record(&mut self, fields: &'v [(String, Value)], r: &Record, loc: Loc) -> Option<Value> {
        let mark = self.marks.push(fields, r);
        let out = self.record_fields(fields, r, mark, loc);
        self.marks.pop(mark);
        out
    }

    /// [`Walker::record`], with the record's fields marked at `mark`.
    fn record_fields(&mut self, fields: &'v [(String, Value)], r: &Record, mark: Mark, loc: Loc) -> Option<Value> {
        let mut ok = self.missing_fields(r, mark, loc)?;
        let mut out = Vec::with_capacity(fields.len());
        for (i, (key, x)) in fields.iter().enumerate() {
            if self.stopped() {
                return None;
            }
            let at = field_of(loc, i);
            match self.marks.place(mark, i).map(|place| &r.fields[place]) {
                Some(f) => {
                    if let Some(d) = &f.deprecated {
                        self.deprecated_field(key, d, at_key(at, loc));
                    }
                    match self.child(Step::Field(key), |w| w.value(x, &f.ty, at.map(|(_, n)| n))) {
                        Some(x) => out.push((key.clone(), x)),
                        None => ok = false,
                    }
                }
                None if self.decoding() && !r.closed => {}
                None => ok &= self.unlisted_field(key, r, mark, at_key(at, loc)),
            }
        }
        ok.then(|| self.out(|| Value::Record(unique(out))))
    }

    /// Each required field missing from the record marked at `mark` is an
    /// error of its own, all at the record (spec §14, "Every error"): whether
    /// none is, or None if the walk stopped.
    #[inline(never)]
    fn missing_fields(&mut self, r: &Record, mark: Mark, loc: Loc) -> Option<bool> {
        let missing: Vec<String> = (r.required().iter())
            .filter(|&&i| !self.marks.has(mark, r, i))
            .map(|&i| quote_key(&r.fields[i].key))
            .collect();
        for key in &missing {
            if self.stopped() {
                return None;
            }
            let start = loc.map(|n| n.start..n.start + 1);
            let visible = if self.schema.secrets().below_record(r) { Visible::Nothing } else { Visible::Span };
            self.report(Severity::Error, Code::MissingField, format!("missing field {key}"), At(start, visible));
        }
        Some(missing.is_empty())
    }

    /// The hint for the deprecated field `key`, at the field's value, as `unlisted-field` is (spec §14).
    #[inline(never)]
    fn deprecated_field(&mut self, key: &'v str, d: &Deprecation, at: At) {
        self.path.push(Step::Field(key));
        self.report(Severity::Hint, Code::Deprecated, d.note(&quote_key(key)), at);
        self.path.pop();
    }

    /// The field `key`, which the record's type doesn't list: an error in a
    /// closed record, else a hint. Whether it is allowed.
    #[inline(never)]
    fn unlisted_field(&mut self, key: &'v str, r: &Record, mark: Mark, at: At) -> bool {
        // A hint past the cap is only counted: no suggestion is looked for.
        if !r.closed && !self.decoding() && self.hints >= MAX_HINTS {
            self.hints_left_out += 1;
            return true;
        }
        let unused =
            (r.fields.iter().enumerate()).filter(|&(i, _)| !self.marks.has(mark, r, i)).map(|(_, f)| f.key.as_str());
        let hint = suggest(key, unused);
        self.path.push(Step::Field(key));
        if r.closed {
            let message = format!("{} is not a field of this closed record.{hint}", quote_key(key));
            self.report(Severity::Error, Code::UnknownField, message, at);
        } else {
            let message = format!("{} is not in the schema; a reader ignores it.{hint}", quote_key(key));
            self.report(Severity::Hint, Code::UnlistedField, message, at);
        }
        self.path.pop();
        !r.closed
    }

    fn variant(&mut self, v: &'v Value, var: &Variant, ty: &Type, loc: Loc) -> Option<Value> {
        let Value::Variant { tag, args } = v else { return self.mismatch(v, ty, loc) };
        let Some(case) = var.case(tag) else { return self.unlisted_tag(v, tag, var, loc) };
        if let Some(d) = &case.deprecated {
            self.report(Severity::Hint, Code::Deprecated, d.note(tag), at_tag(loc));
        }
        self.payload(tag, args, case, loc)
    }

    /// The variant `v`, whose `tag` isn't a case of `var`: kept as an
    /// unknown value if `var` is open (with a hint when checking), else an error.
    #[inline(never)]
    fn unlisted_tag(&mut self, v: &Value, tag: &Tag, var: &Variant, loc: Loc) -> Option<Value> {
        if var.open && self.decoding() {
            return self.raw(v, loc);
        }
        let hint = suggest(tag, var.cases.iter().map(|c| c.tag.as_str()));
        if var.open {
            // `< >` lists no tags: any tag is meant, so there is nothing to hint.
            if !var.cases.is_empty() {
                let message = format!("{tag} is not in the schema; a reader keeps it as an unknown value.{hint}");
                self.report(Severity::Hint, Code::UnlistedTag, message, at_tag(loc));
            }
            return self.raw(v, loc);
        }
        let message = format!("{tag} is not allowed here: expected {}.{hint}", tags(var));
        self.report(Severity::Error, Code::UnknownTag, message, at_tag(loc));
        None
    }

    /// A record case's payload that isn't one record: the wrong payload (spec §15).
    fn not_one_record(&mut self, tag: &str, args: &[Value], case: &Case, loc: Loc) -> Option<Value> {
        let fix = self.payload_fix(tag, &case.payload);
        let got = match args {
            [] => "no payload".to_owned(),
            // It has no type here.
            [x] if self.guarded() => kind(x).into(),
            [x] => found(x),
            _ => format!("{} arguments", args.len()),
        };
        self.wrong_payload(format!("{tag} takes one argument, a record; found {got}"), fix, args, loc)
    }

    fn payload(&mut self, tag: &Tag, args: &'v [Value], case: &Case, loc: Loc) -> Option<Value> {
        match &case.payload {
            Payload::None if args.is_empty() => Some(self.out(|| Value::from(tag.clone()))),
            Payload::Positional(items) if items.len() == args.len() => {
                self.items(args.iter().zip(items), loc).map(|xs| self.out(|| variant(tag, xs)))
            }
            Payload::None | Payload::Positional(_) => self.wrong_count(tag, args, case, loc),
            Payload::Record(_) | Payload::Named(_) => self.record_payload(tag, args, case, loc),
        }
    }

    /// The payload of a record case, `Tag { … }`: the record is at the variant's level and place.
    fn record_payload(&mut self, tag: &Tag, args: &'v [Value], case: &Case, loc: Loc) -> Option<Value> {
        let x = match (&case.payload, args) {
            (Payload::Record(r), [Value::Record(fields)]) => self.record(fields.as_slice(), r, item_of(loc, 0))?,
            // A record case too: `Wrap Box` takes `Wrap { … }`, and errors are at the same places.
            (Payload::Named(t), [x @ Value::Record(_)]) => self.value(x, t, item_of(loc, 0))?,
            // Anything else, `Circle(1.5)` too, is the wrong payload (spec §15).
            _ => return self.not_one_record(tag, args, case, loc),
        };
        Some(self.out(|| variant(tag, vec![x])))
    }

    /// `args`, of a case with no payload or a positional one, are too many or too few.
    #[inline(never)]
    fn wrong_count(&mut self, tag: &Tag, args: &[Value], case: &Case, loc: Loc) -> Option<Value> {
        let message = match &case.payload {
            Payload::Positional(items) => {
                let n = items.len();
                let described: Vec<String> = items.iter().map(|t| self.schema.describe(t)).collect();
                let s = if n == 1 { "" } else { "s" };
                format!("{tag} takes {n} argument{s} ({}), found {}", described.join(", "), args.len())
            }
            _ => format!("{tag} takes no payload"),
        };
        let fix = self.payload_fix(tag, &case.payload);
        self.wrong_payload(message, fix, args, loc)
    }
}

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
#[derive(Debug, Clone, Copy)]
enum Step<'v> {
    Field(&'v str),
    Index(usize),
}

impl Step<'_> {
    fn segment(&self) -> Segment {
        match *self {
            Step::Field(k) => Segment::Field(k.to_owned()),
            Step::Index(i) => Segment::Index(i),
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

/// The number [`whole`] gave for `text`: `text` itself, or 0 for `-0`.
fn integer(text: &Number, whole: &str) -> Number {
    match whole.len() == text.len() {
        true => text.clone(),
        false => Number::from(0),
    }
}

/// A record of fields taken from a record read, whose keys are unique.
fn unique(fields: Vec<(String, Value)>) -> haus::Record {
    // Its keys were read within the reader's limits, which may be larger than the defaults.
    let read = haus::Limits { max_string_length: usize::MAX, ..haus::Limits::default() };
    haus::Record::from_fields_with(fields, &read).expect("the keys of a record read are unique, and no deeper than it")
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

/// At most `n` characters of `text`, then `…`.
fn shorten(text: &str, n: usize) -> String {
    match text.char_indices().nth(n) {
        Some((i, _)) => format!("{}…", &text[..i]),
        None => text.to_owned(),
    }
}

fn short(text: &str) -> String {
    shorten(text, 30)
}

/// A short description of a value, for messages.
fn found(v: &Value) -> String {
    match v {
        Value::String(s) if s.chars().count() > 20 => "a string".into(),
        Value::String(s) => format!("the string {}", json_quote(s)),
        Value::Number(n) => format!("the number {}", shorten(n, 20)),
        Value::Bytes(_) => "bytes".into(),
        Value::Array(_) => "an array".into(),
        Value::Record(_) => "a record".into(),
        Value::Variant { tag, .. } => format!("the tag {}", shorten(tag, 30)),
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
/// 40 characters as shown, a cut marked with `…`, and escaped (spec §9, item 2).
fn quote_key(k: &str) -> String {
    let bare = k.starts_with(|c: char| c.is_ascii_lowercase() || c == '_')
        && k.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_');
    crate::quote(&if bare { k.to_owned() } else { json_quote(k) })
}

/// A key that a path writes after a dot: `.price`.
pub(crate) fn is_word(k: &str) -> bool {
    k.starts_with(|c: char| c.is_ascii_lowercase() || c == '_')
        && k.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_')
}

/// `s` as a JSON string, as JavaScript's `JSON.stringify` writes it.
fn json_quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// The most characters of a word "did you mean" looks at.
const MAX_WORD: usize = 64;

/// The characters of `word` in lowercase, for "did you mean"; None for one
/// with more than [`MAX_WORD`], found without reading on: a key of the data
/// may have millions.
fn lowercase(word: &str) -> Option<Vec<char>> {
    let short = word.chars().nth(MAX_WORD).is_none();
    short.then(|| word.to_lowercase().chars().collect()).filter(|chars: &Vec<char>| chars.len() <= MAX_WORD)
}

/// Edit distance, for "did you mean"; 3 or more for words far apart in length.
fn distance(a: &[char], b: &[char]) -> usize {
    if a.len().abs_diff(b.len()) > 2 {
        return 3;
    }
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for i in 1..=a.len() {
        let mut cur = vec![i];
        for j in 1..=b.len() {
            cur.push((prev[j] + 1).min(cur[j - 1] + 1).min(prev[j - 1] + usize::from(a[i - 1] != b[j - 1])));
        }
        prev = cur;
    }
    prev[b.len()]
}

/// ` Did you mean quantity?`, for the closest candidate within two edits; or nothing.
fn suggest<'a>(word: &str, candidates: impl Iterator<Item = &'a str>) -> String {
    let Some(word) = lowercase(word) else { return String::new() };
    let mut best: Option<(&str, usize)> = None;
    for c in candidates {
        let d = lowercase(c).map_or(3, |c| distance(&word, &c));
        if d < best.map_or(3, |(_, b)| b) {
            best = Some((c, d));
        }
    }
    best.map_or(String::new(), |(c, _)| format!(" Did you mean {c}?"))
}

#[cfg(test)]
mod tests {
    use super::spelled;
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
