//! One problem found in a file: its JSON form (spec §17 and a severity),
//! and its text with a source excerpt (annotate-snippets).

use crate::codes::Code;
use crate::json::{Members, n, s};
use crate::output::{escaped, needs_escape};
use annotate_snippets::{AnnotationKind, Group, Level, Origin, Renderer, Snippet};
use haus::json::Json;
use haus::{ErrorCode, SyntaxError};
use haus_schema::{Issue, Visible};
use std::ops::Range;

/// How bad a diagnostic is. Only errors fail a check.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Severity {
    /// The file is invalid.
    Error,
    /// Allowed, but probably not meant: an attribute this version doesn't
    /// know, a deprecated type used in a schema.
    Warning,
    /// Allowed, maybe not meant: a field or tag the schema doesn't list, a
    /// deprecated one the data uses.
    Hint,
}

impl Severity {
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Error => "error",
            Severity::Warning => "warning",
            Severity::Hint => "hint",
        }
    }
}

#[derive(Debug, Clone)]
pub struct Diagnostic {
    pub severity: Severity,
    pub code: Code,
    pub message: String,
    /// The file the place is in, when it isn't the file checked (its schema).
    pub file: Option<String>,
    /// Line and column, 1-based, columns in code points (spec §8).
    pub position: Option<(usize, usize)>,
    /// The place in the value: `$.items[2].price`.
    pub path: Option<String>,
    pub expected: Option<String>,
    pub found: Option<String>,
    pub hint: String,
    /// For `rule-rejected`: the id of the type whose rule rejected the
    /// value (the member `type`, rules.md §9.5).
    pub type_id: Option<String>,
    /// What of its line may be shown: less where a secret may be.
    visible: Visible,
    excerpt: Option<Excerpt>,
}

/// The source line a diagnostic points into, and the part it points at.
#[derive(Debug, Clone)]
struct Excerpt {
    line: String,
    span: Range<usize>,
}

impl Diagnostic {
    pub fn new(severity: Severity, code: impl Into<Code>, message: impl Into<String>) -> Diagnostic {
        let code = code.into();
        Diagnostic {
            severity,
            code,
            message: message.into(),
            file: None,
            position: None,
            path: None,
            expected: None,
            found: None,
            hint: code.hint().to_owned(),
            type_id: None,
            visible: Visible::Line,
            excerpt: None,
        }
    }

    /// The same diagnostic, with a fix for this case.
    pub fn with_hint(self, hint: impl Into<String>) -> Diagnostic {
        Diagnostic { hint: hint.into(), ..self }
    }

    /// A syntax error in `text` (None: the text isn't at hand, as in a stream).
    pub fn syntax(e: &SyntaxError, text: Option<&str>) -> Diagnostic {
        Diagnostic {
            position: Some((e.line, e.column)),
            expected: e.expected().map(str::to_owned),
            found: e.found().map(str::to_owned),
            hint: e.hint().to_owned(),
            excerpt: text.map(|t| Excerpt::new(t, e.offset..e.offset)),
            ..Diagnostic::new(Severity::Error, e.code, &e.reason)
        }
    }

    /// Why `text` isn't formatted: a mistake in it, or its layout would be
    /// over the text limit.
    pub fn format(e: &haus::Error, text: Option<&str>) -> Diagnostic {
        match e {
            haus::Error::Syntax(e) => Diagnostic::syntax(e, text),
            haus::Error::Encode(e) => Diagnostic {
                path: Some(e.place()),
                hint: e.hint().to_owned(),
                ..Diagnostic::new(Severity::Error, e.code, &e.reason)
            },
            // Formatting text reads and decodes nothing.
            e => Diagnostic::new(Severity::Error, e.code().unwrap_or(ErrorCode::CannotEncode), e.to_string()),
        }
    }

    /// The same diagnostic, for a text that may hold a secret where it is:
    /// nothing of its line is shown.
    pub fn hidden(self) -> Diagnostic {
        Diagnostic { visible: Visible::Nothing, excerpt: None, ..self }
    }

    /// What a schema check found in the data file `text`.
    pub fn issue(i: &Issue, text: &str) -> Diagnostic {
        let severity = match i.severity {
            haus_schema::Severity::Error => Severity::Error,
            haus_schema::Severity::Hint => Severity::Hint,
        };
        if let Some(e) = i.syntax() {
            let d = Diagnostic::syntax(e, Some(text));
            return if i.visible() == Visible::Line { d } else { d.hidden() };
        }
        Diagnostic {
            position: i.position.map(|p| (p.line, p.column)),
            // Keys cut at 40 characters as shown (spec §14, "Showing issues").
            path: Some(i.path_string()),
            hint: i.hint().to_owned(),
            type_id: i.rejection().map(|r| r.type_id().to_owned()),
            visible: i.visible(),
            excerpt: i.span.clone().and_then(|span| excerpt(i.visible(), text, span)),
            ..Diagnostic::new(severity, i.code, &i.message)
        }
    }

    /// An error or warning about a schema file whose text is `text`.
    pub fn schema(e: &haus_schema::Error, severity: Severity, text: Option<&str>) -> Diagnostic {
        let excerpt = text.zip(e.position()).map(|(t, (line, column))| {
            let at = offset(t, line, column);
            Excerpt::new(t, at..at)
        });
        Diagnostic {
            position: e.position(),
            hint: e.hint().to_owned(),
            excerpt,
            ..Diagnostic::new(severity, schema_code(e), e.reason())
        }
    }

    /// The same diagnostic, at `span` of `text`.
    pub fn at(self, text: &str, span: Range<usize>) -> Diagnostic {
        let (line, column) = position(text, span.start);
        Diagnostic { position: Some((line, column)), excerpt: excerpt(self.visible, text, span), ..self }
    }

    /// The same diagnostic, for text that starts on line `line` of the file
    /// rather than on line 1 (a value of a stream, from its excerpt).
    pub fn on_line(self, line: usize) -> Diagnostic {
        Diagnostic { position: self.position.map(|(l, c)| (l + line - 1, c)), ..self }
    }

    /// The same diagnostic, at `line` and `column`, without an excerpt.
    pub fn placed(self, line: usize, column: usize) -> Diagnostic {
        Diagnostic { position: Some((line, column)), excerpt: None, ..self }
    }

    /// The same diagnostic, in the file `file` rather than the one checked.
    pub fn in_file(self, file: String) -> Diagnostic {
        Diagnostic { file: Some(file), ..self }
    }

    /// The JSON form: spec §17's members, the severity first, and `file`
    /// after the message when the place is in another file.
    pub fn to_json(&self) -> Json {
        let mut m = Members::default();
        m.add("severity", s(self.severity.as_str()));
        m.add("code", s(self.code.as_str()));
        m.add("message", s(&self.message));
        m.opt("file", self.file.as_deref().map(s));
        if let Some((line, column)) = self.position {
            m.add("line", n(line));
            m.add("column", n(column));
        }
        m.opt("path", self.path.as_deref().map(s));
        m.opt("expected", self.expected.as_deref().map(s));
        m.opt("found", self.found.as_deref().map(s));
        m.add("hint", s(&self.hint));
        m.opt("type", self.type_id.as_deref().map(s));
        m.add("docs", s(&self.code.docs()));
        m.into()
    }

    /// The text for people: title, place, source line with a caret, the
    /// place in the value, the hint and the docs. `name` is the file checked.
    pub fn render(&self, name: &str, renderer: &Renderer) -> String {
        let note = self.file.is_some().then(|| format!("while checking {} against this schema", escaped(name)));
        self.render_at(self.file.as_deref().unwrap_or(name), note, renderer)
    }

    /// The text for people, for a diagnostic about its own `file` (or none).
    pub fn render_alone(&self, renderer: &Renderer) -> String {
        self.render_at(self.file.as_deref().unwrap_or_default(), None, renderer)
    }

    fn render_at(&self, file: &str, note: Option<String>, renderer: &Renderer) -> String {
        let file = escaped(file);
        let file = file.as_str();
        let level = match self.severity {
            Severity::Error => Level::ERROR,
            Severity::Warning => Level::WARNING,
            Severity::Hint => Level::INFO.with_name("hint"),
        };
        let title = level.primary_title(&self.message).id(self.code.as_str());
        let mut group = match (&self.excerpt, self.position) {
            (Some(x), Some((line, column))) => {
                let annotation = AnnotationKind::Primary.span(x.span.clone());
                let snippet = Snippet::source(&x.line).line_start(line).annotation(annotation);
                match self.visible {
                    // Its column isn't the one in the line, of which `…` stands for the rest.
                    Visible::Span => title.element(Origin::path(file).line(line).char_column(column)).element(snippet),
                    _ => title.element(snippet.path(file)),
                }
            }
            _ if file.is_empty() => Group::with_title(title),
            (None, Some((line, column))) => title.element(Origin::path(file).line(line).char_column(column)),
            _ => title.element(Origin::path(file)),
        };
        if let Some(note) = note {
            group = group.element(Level::NOTE.message(note));
        }
        if let Some(path) = &self.path {
            group = group.element(Level::NOTE.with_name("at").message(path));
        }
        if let Some(type_id) = &self.type_id {
            group = group.element(Level::NOTE.with_name("rule").message(format!("the rule of {type_id}")));
        }
        let group = group
            .element(Level::HELP.with_name("hint").message(&self.hint))
            .element(Level::NOTE.with_name("docs").message(self.code.docs()));
        let text = renderer.render(&[group]);
        match self.visible {
            // The renderer has a line `:::` before a snippet whose place was given apart.
            Visible::Span => text.lines().filter(|l| !is_separator(l)).collect::<Vec<_>>().join("\n"),
            _ => text,
        }
    }
}

/// Whether `line` of a diagnostic is ` ::: ` alone, colored or not.
fn is_separator(line: &str) -> bool {
    line.starts_with(' ') && line.trim_end_matches("\x1b[0m").trim_end().ends_with(":::")
}

/// `bytes` as text, or the `invalid-utf8` error, at the first bad byte.
pub fn utf8(bytes: &[u8]) -> Result<&str, Box<Diagnostic>> {
    std::str::from_utf8(bytes).map_err(|_| {
        let lossy = String::from_utf8_lossy(bytes);
        Box::new(match haus::parse_bytes(bytes) {
            Err(e) => Diagnostic::syntax(&e, Some(&lossy)),
            Ok(_) => Diagnostic::new(Severity::Error, ErrorCode::InvalidUtf8, "invalid UTF-8"),
        })
    })
}

/// The most characters of a source line an excerpt shows, its `…` marks
/// included (spec §14, "Showing issues", schema.check.shown-excerpt).
const WINDOW: usize = 80;
/// How many characters an excerpt shows before the issue's column, at most.
const BEFORE: usize = 30;

/// The excerpt at `span` of `text`, of which `visible` may be shown.
fn excerpt(visible: Visible, text: &str, span: Range<usize>) -> Option<Excerpt> {
    match visible {
        Visible::Line => Some(Excerpt::new(text, span)),
        Visible::Span => Some(Excerpt::only(text, span)),
        Visible::Nothing => None,
    }
}

impl Excerpt {
    /// The line of `text` where `span` starts, and the part of `span` on it:
    /// at least one character, unless the span is at the end of the line.
    /// Only a window of at most [`WINDOW`] characters of the line around the
    /// span's start is shown, never the whole line (one line can hold a
    /// whole file), a cut marked with `…`; its CR isn't shown, and its
    /// control and bidirectional characters are escaped as messages escape
    /// them (spec §9, item 2). Only the window is looked at, past the line's
    /// bounds.
    fn new(text: &str, span: Range<usize>) -> Excerpt {
        let start = floor(text, span.start);
        let begin = text[..start].rfind('\n').map_or(0, |i| i + 1);
        let end = text[start..].find('\n').map_or(text.len(), |i| start + i);
        let line = &text[begin..end];
        let line = line.strip_suffix('\r').unwrap_or(line);
        let from = (start - begin).min(line.len());
        let to = floor(line, span.end.saturating_sub(begin).clamp(from, line.len()));
        let to = match line[from..].chars().next() {
            Some(c) if to == from => from + c.len_utf8(),
            _ => to,
        };
        // The window: up to BEFORE characters before the span, then as many as fit.
        let left = line[..from].char_indices().rev().nth(BEFORE - 1).map_or(0, |(i, _)| i);
        let room = WINDOW - usize::from(left > 0);
        let mut right = line[left..].char_indices().nth(room).map_or(line.len(), |(i, _)| left + i);
        if right < line.len() {
            // Room for the `…` at the end.
            right = left + line[left..right].char_indices().next_back().map_or(0, |(i, _)| i);
        }
        let (mut shown_line, mut span) = shown(&line[left..right], from - left..to.min(right).max(from) - left);
        if left > 0 {
            shown_line.insert(0, '…');
            span = span.start + '…'.len_utf8()..span.end + '…'.len_utf8();
        }
        if right < line.len() {
            shown_line.push('…');
        }
        Excerpt { line: shown_line, span }
    }

    /// The part of `span` on the line where it starts, and `…` for whatever
    /// is before and after it: how much there is isn't shown either. At most
    /// [`WINDOW`] characters, as [`Excerpt::new`] shows.
    fn only(text: &str, span: Range<usize>) -> Excerpt {
        let (start, end) = (floor(text, span.start), floor(text, span.end));
        let part = text[start..end].lines().next().unwrap_or_default();
        let cut = part.char_indices().nth(WINDOW - 2).map_or(part, |(i, _)| &part[..i]);
        let (part, _) = shown(cut, 0..0);
        let before = if text[..start].ends_with('\n') || start == 0 { "" } else { "…" };
        let rest = &text[start + cut.len()..];
        let after = if rest.is_empty() || rest.starts_with(['\n', '\r']) { "" } else { "…" };
        Excerpt { span: before.len()..before.len() + part.len(), line: format!("{before}{part}{after}") }
    }
}

/// `line` with its control, bidirectional and line-separator characters
/// escaped as `\u{…}` (spec §9, item 2), and `span` moved along.
fn shown(line: &str, span: Range<usize>) -> (String, Range<usize>) {
    let mut out = String::with_capacity(line.len());
    let mut moved = span.clone();
    for (i, c) in line.char_indices() {
        if i == span.start {
            moved.start = out.len();
        }
        if i == span.end {
            moved.end = out.len();
        }
        match needs_escape(c) {
            true => out.push_str(&format!("\\u{{{:X}}}", c as u32)),
            false => out.push(c),
        }
    }
    if span.start >= line.len() {
        moved.start = out.len();
    }
    if span.end >= line.len() {
        moved.end = out.len();
    }
    (out, moved)
}

fn floor(text: &str, mut i: usize) -> usize {
    i = i.min(text.len());
    while !text.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// The code of an error loading a schema or a package. Each has one: only a
/// build's configuration (its codecs) makes errors without, and the command
/// sets no codecs.
pub fn schema_code(e: &haus_schema::Error) -> ErrorCode {
    e.code().unwrap_or(ErrorCode::SchemaSyntax)
}

/// The byte offset of 1-based `line` and `column` (in code points).
fn offset(text: &str, line: usize, column: usize) -> usize {
    let start = if line <= 1 { 0 } else { text.match_indices('\n').nth(line - 2).map_or(text.len(), |(i, _)| i + 1) };
    text[start..].char_indices().nth(column.saturating_sub(1)).map_or(text.len(), |(i, _)| start + i)
}

/// The 1-based line and column (in code points) of byte offset `at`.
pub fn position(text: &str, at: usize) -> (usize, usize) {
    let at = floor(text, at);
    let before = &text[..at];
    let line_start = before.rfind('\n').map_or(0, |i| i + 1);
    let line = before.matches('\n').count() + 1;
    let column = before[line_start..].chars().count() + 1;
    (line, column)
}
