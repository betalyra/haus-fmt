//! haus schema files (`.schema.haus`, spec §14), and data checked against
//! them at runtime (spec §15).
//!
//! ```
//! use haus_schema::Schema;
//!
//! let schema = Schema::parse("type Root = { id: Int, tags: Array String }").unwrap();
//! let value = haus::parse(r#"{ id: 0x10, tags: ["a"], note: "ignored" }"#).unwrap().remove(0);
//! // Decoding gives the value a writer writes back (spec §15): `0x10` is `16`,
//! // and the open record drops the field it doesn't list.
//! let decoded = schema.decode("Root", &value).unwrap();
//! assert_eq!(haus::canonical(&decoded.reveal()), r#"{id:16,tags:["a"]}"#);
//!
//! // Checking reports every problem, with its place in the text, and hints.
//! let issues = schema.check_text("Root", "{\n  id: \"7\",\n  tgs: [],\n}");
//! let shown: Vec<String> = issues
//!     .iter()
//!     .map(|i| {
//!         let at = i.position.unwrap();
//!         format!("{}:{} {} {}", at.line, at.column, i.severity, i)
//!     })
//!     .collect();
//! assert_eq!(shown, [
//!     "1:1 error missing field tags at $",
//!     r#"2:7 error expected Int, found the string "7" at $.id"#,
//!     "3:3 hint tgs is not in the schema; a reader ignores it. Did you mean tags? at $.tgs",
//! ]);
//! ```
//!
//! - [`Schema`]: a schema file parsed, its imports resolved (the standard
//!   modules std/time and std/uuid, relative files, and schema packages
//!   found by a [`Locator`]) and checked: every rule of §13.3 for imports
//!   and of §14 for invalid schemas, and its rules and those of every file
//!   and package it reaches loaded (spec/rules.md §8).
//! - [`Schema::decode`] and [`Schema::decode_stream`]: decode a [`haus::Value`]
//!   with a type exactly as §15 says, giving the value an encoder writes back
//!   (floats in their one spelling, `-0` as an integer `0`, fields an open
//!   record ignores left out), or the first error, with its path. The
//!   result is a [`Decoded`]: its secrets print as `<redacted>`, and only
//!   [`Decoded::reveal`] makes it a [`haus::Value`] again, which the
//!   canonical form, the hash and the writers take (spec §15, "Secrets").
//!   [`Schema::encode`] encodes it with the schema, refusing its secrets
//!   unless asked to reveal them ([`EncodeOptions::reveal_secrets`]).
//! - Rules (spec/rules.md): every type's rule in the rule language, in the
//!   schema, the standard modules and the packages it imports, is checked
//!   on the value its shape decoded, always, when decoding, encoding and
//!   checking (a value one rejects is `rule-rejected`: [`Issue::rejection`]
//!   names the type; std/time's rules give `invalid-time`, spec §15). A
//!   package whose manifest still has the field `rules` of packages.md 0.2
//!   is `package-manifest` where a schema reaches it.
//! - [`Schema::check_text`] and [`Schema::check`]: every problem in a data file
//!   (up to 200 errors; hints don't count), with positions, and hints for
//!   fields and tags an open type doesn't list and for deprecated ones: what
//!   `haus check` and editors show. Every error, as a set (spec §14, "Every
//!   error"); [`Schema::check_text_report`] and [`Schema::check_report`] also
//!   stop at the first one if asked ([`CheckOptions::first`]) and say whether
//!   they stopped at the cap. A `Stream` is checked item by item: a syntax
//!   error ends the check after the items before it, and so does invalid
//!   UTF-8 in a file's bytes ([`Schema::check_bytes_report`]), an error of
//!   the item it is in. [`Schema::check_stream`]
//!   checks a stream's values as they arrive, with one cap for all of them.
//! - [`Locator`]: where packages are: [`Explicit`] (packages given by the
//!   user) and [`Packages`] (a Cargo crate's direct dependencies).
//!   Neither searches for packages, such as in `node_modules` (packages.md §2).
//! - Relative imports stay inside the build's root ([`Options::root`]: by
//!   default the directory of the schema file loaded), and every file is
//!   read as a regular file, by its real path, without following a link at
//!   its last name and without blocking (spec §13.3, "Files read").
//! - [`syntax`]: the syntax tree of one schema file, and [`packages`]: the
//!   manifest and what package files follow. [`STD_MODULES`]: the texts of
//!   the standard modules. haus-fmt-build generates code
//!   from these.

mod check;
mod cost;
mod decoded;
mod examples;
mod files;
mod graph;
mod instances;
mod lexical;
mod locate;
mod locator;
pub mod packages;
mod report;
mod resolve;
pub mod rulelang;
mod secrets;
mod sources;
pub mod syntax;
mod types;

pub use secrets::Visible;
pub use sources::{Folder, Package, PackageText, Sources, read_folder};

pub use check::{
    CheckOptions, CheckReport, EncodeOptions, Issue, MAX_ERRORS, MAX_HINTS, Position, Segment, Severity, StreamCheck,
};
pub use cost::{Cost, MAX_LOAD_COST};
pub use decoded::Decoded;
pub use examples::ExamplesReport;
pub use files::{FileCache, MAX_ENTRIES, MAX_FILE, MAX_FILES, MAX_TEXTS};
#[doc(hidden)]
pub use files::{Opened, Together, open_regular, read_regular};
#[doc(hidden)]
pub use graph::components;
pub use locator::{Explicit, Location, Locator, NoImports, Or};
pub use packages::{Manifest, Packages};
pub use report::compile_report;
pub use resolve::{Definition, MAX_WARNINGS, Options, Schema, SchemaFile, SchemaPackage, TEXT_SCHEMA_ID};
pub use types::{Builtin, Case, Deprecation, Field, Instance, InstanceId, Payload, Record, Type, TypeId, Variant};

// A built schema, its types and its errors are Send and Sync (checked here,
// at compile time): a schema doesn't change once it is built, so threads
// may share one. A FileCache (Rc inside) belongs to one load on one thread.
const _: () = {
    const fn shared<T: Send + Sync>() {}
    shared::<Schema>();
    shared::<SchemaFile>();
    shared::<SchemaPackage>();
    shared::<Definition>();
    shared::<Type>();
    shared::<Instance>();
    shared::<Record>();
    shared::<Variant>();
    shared::<Issue>();
    shared::<CheckReport>();
    shared::<Decoded>();
    shared::<Error>();
    shared::<Manifest>();
    shared::<Packages>();
    shared::<Explicit>();
    shared::<Package>();
    shared::<Sources>();
    shared::<syntax::File>();
};

/// The standard modules that ship with haus (spec §13.2), by module: their
/// schema texts, rules included, byte for byte the files of `spec/std`.
/// std/time's types are built in (spec §15) and checked by `haus::time`;
/// std/uuid is loaded from its text, as any imported file.
pub const STD_MODULES: [(&str, &str); 2] =
    [("std/time", include_str!("../std/time.schema.haus")), ("std/uuid", include_str!("../std/uuid.schema.haus"))];

/// The text of the standard module `module` (`std/uuid`), if there is one.
pub fn std_module(module: &str) -> Option<&'static str> {
    STD_MODULES.iter().find(|(m, _)| *m == module).map(|(_, text)| *text)
}

use haus::ErrorCode;
use std::env;
use std::fmt::{self, Display};
use std::iter;
use std::path::{Path, PathBuf};

/// What went wrong, and where: `src/order.schema.haus:3:5: unknown type Strin`,
/// with its code (spec §17), or a mistake in the configuration of a build,
/// which has none ([`Error::config`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    path: Option<PathBuf>,
    /// Line and column, 1-based.
    position: Option<(usize, usize)>,
    reason: String,
    code: Option<ErrorCode>,
    hint: Option<String>,
}

impl Error {
    /// An error without a place.
    pub fn new(code: ErrorCode, reason: impl Display) -> Error {
        Error { code: Some(code), ..Error::config(reason) }
    }

    /// A mistake in how a build is configured, not in a schema or data,
    /// so without a code of §17: two codecs for one id (spec §13.4).
    pub fn config(reason: impl Display) -> Error {
        Error { path: None, position: None, reason: reason.to_string(), code: None, hint: None }
    }

    /// An error about the file at `path`.
    pub fn at(path: &Path, code: ErrorCode, reason: impl Display) -> Error {
        Error::new(code, reason).in_file(path)
    }

    /// The same error, in the file at `path`.
    pub fn in_file(self, path: &Path) -> Error {
        Error { path: Some(path.to_owned()), ..self }
    }

    /// The same error, with a fix for this case, better than the code's.
    pub fn with_hint(self, hint: impl Into<String>) -> Error {
        Error { hint: Some(hint.into()), ..self }
    }

    /// The file it is in, if known.
    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    /// Line and column (1-based, columns in code points), if known.
    pub fn position(&self) -> Option<(usize, usize)> {
        self.position
    }

    /// The message, without the place.
    pub fn reason(&self) -> &str {
        &self.reason
    }

    /// Which mistake it is (spec §17): `unknown-type`, or for a warning
    /// `unknown-attribute` or `deprecated`. None for a mistake in the
    /// configuration of a build ([`Error::config`]).
    pub fn code(&self) -> Option<ErrorCode> {
        self.code
    }

    /// A concrete fix: the one for this case, or the catalogue's for the code.
    pub fn hint(&self) -> &str {
        self.hint.as_deref().or(self.code.map(|c| c.hint())).unwrap_or_default()
    }

    /// The documentation of the code: `https://haus-fmt.org/docs/errors#<code>`.
    pub fn docs(&self) -> Option<String> {
        self.code.map(|c| c.docs())
    }

    /// The JSON form of spec §17: `{ code, message, line?, column?, hint, docs }`;
    /// None for a mistake in the configuration of a build, which has no code.
    pub fn to_json(&self) -> Option<String> {
        let json = haus::ErrorJson {
            code: self.code?,
            message: &self.reason,
            position: self.position,
            path: None,
            expected: None,
            found: None,
            hint: self.hint(),
            type_id: None,
        };
        Some(json.write())
    }
}

impl From<syntax::Error> for Error {
    fn from(e: syntax::Error) -> Error {
        // A well-known type that needs its import: `unknown type Date (import it with: import std/time (Date))`.
        let hint = e
            .reason
            .split_once("(import it with: ")
            .and_then(|(_, rest)| rest.strip_suffix(')'))
            .map(|how| format!("Import it with: {how}."))
            .or_else(|| {
                syntax::import_version_hint(&e.reason).filter(|_| e.code == ErrorCode::ImportVersion).map(str::to_owned)
            })
            .or_else(|| syntax::uuid_moved_hint(&e.reason).filter(|_| e.code == ErrorCode::ImportNotFound));
        Error { position: Some((e.line, e.column)), hint, ..Error::new(e.code, e.reason) }
    }
}

impl Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let path = self.path.as_deref().map(plain);
        let position = self.position.map(|(line, column)| format!("{line}:{column}"));
        match [path, position].into_iter().flatten().collect::<Vec<_>>().join(":") {
            at if at.is_empty() => f.write_str(&self.reason),
            at => write!(f, "{at}: {}", self.reason),
        }
    }
}

impl std::error::Error for Error {}

/// Something a schema allows but probably doesn't mean, with where it is:
/// `3:1: unknown attribute @since: this version of haus ignores it`.
pub type Warning = Error;

type Result<T, E = Error> = std::result::Result<T, E>;

/// Text from the input, for a message (spec §9, item 2): control and
/// bidirectional characters escaped as `\u{…}`, and at most 40 characters as
/// shown, a cut marked with `…`. Every message that shows text of a schema,
/// of data or of a manifest shows it with this or [`quote_string`]; the
/// command line's messages do too.
#[doc(hidden)]
pub fn quote(text: &str) -> String {
    cut(text.chars().map(escape), MAX_QUOTED)
}

/// A number for a message, a `,` between its thousands.
pub(crate) fn grouped(n: u64) -> String {
    let digits = n.to_string();
    let comma = |i: usize| (i > 0 && (digits.len() - i).is_multiple_of(3)).then_some(',');
    digits.chars().enumerate().flat_map(|(i, c)| comma(i).into_iter().chain([c])).collect()
}

/// [`quote`] for what an import names, which is shown up to 256 characters,
/// as a file's path is ([`shown`]).
#[doc(hidden)]
pub fn quote_module(module: &str) -> String {
    cut(module.chars().map(escape), MAX_PATH)
}

/// [`quote`] for a string, between quotes and with the escapes of one: a
/// longer one is cut, and has no closing quote.
pub(crate) fn quote_string(text: &str) -> String {
    let piece = |c| match c {
        '"' | '\\' => format!("\\{c}"),
        '\n' => "\\n".to_owned(),
        '\r' => "\\r".to_owned(),
        '\t' => "\\t".to_owned(),
        c => escape(c),
    };
    let quote = || iter::once("\"".to_owned());
    cut(quote().chain(text.chars().map(piece)).chain(quote()), MAX_QUOTED)
}

/// The most characters of a quoted text that are shown, and of a path.
const MAX_QUOTED: usize = 40;
const MAX_PATH: usize = 256;

/// The pieces of a text as they are shown, each whole or not at all, within
/// `max` characters. Takes only a few pieces past them, however many there are.
fn cut(pieces: impl Iterator<Item = String>, max: usize) -> String {
    let mut out = String::new();
    let mut used = 0;
    // Where the text is cut if it is longer than `max`: before the first piece
    // that wouldn't leave room for the `…`.
    let mut cut = None;
    for piece in pieces {
        let n = piece.chars().count();
        if used + n > max - 1 && cut.is_none() {
            cut = Some(out.len());
        }
        if used + n > max {
            out.truncate(cut.unwrap_or(out.len()));
            return out + "…";
        }
        out.push_str(&piece);
        used += n;
    }
    out
}

/// A path, for a message: as the platform writes it, with its control and
/// bidirectional characters escaped, up to 256 characters (spec §9, item 2).
pub(crate) fn shown(path: &Path) -> String {
    cut(plain(path).chars().map(escape), MAX_PATH)
}

/// The most characters of a text of a schema that messages show whole:
/// `by`, `otherwise` and the text of `@deprecated`.
pub(crate) const MAX_TEXT: usize = 512;

/// Whether such a text has more than [`MAX_TEXT`] characters.
pub(crate) fn is_long(text: &str) -> bool {
    text.chars().nth(MAX_TEXT).is_some()
}

/// Why such a text can't be shown whole, if it can't: it holds a control
/// character (C0, DEL, C1), a bidirectional control, U+2028 or U+2029, or
/// says nothing, empty or only spaces.
pub(crate) fn unshowable(text: &str) -> Option<String> {
    let bad = |c: &char| {
        c.is_control() || matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}' | '\u{2028}' | '\u{2029}')
    };
    if text.chars().all(|c| c == ' ') {
        return Some("holds no character other than a space".to_owned());
    }
    let c = text.chars().find(bad)?;
    Some(format!("holds U+{:04X}: no control or bidirectional control character, nor U+2028 or U+2029", u32::from(c)))
}

/// A path as people write it. On Windows a real path (`canonicalize`)
/// starts with `\\?\`, which messages leave out, as the other bindings do.
fn plain(path: &Path) -> String {
    let text = path.display().to_string();
    match cfg!(windows) {
        true => without_verbatim(&text),
        false => text,
    }
}

/// A Windows path without the `\\?\` before a drive or a share:
/// `\\?\C:\app` is `C:\app`, `\\?\UNC\host\share` is `\\host\share`. Other
/// paths are kept as they are.
fn without_verbatim(text: &str) -> String {
    let drive = |p: &str| p.as_bytes().get(1) == Some(&b':') && p.starts_with(|c: char| c.is_ascii_alphabetic());
    match text.strip_prefix(r"\\?\") {
        Some(rest) if rest.get(..4).is_some_and(|p| p.eq_ignore_ascii_case(r"UNC\")) => format!(r"\\{}", &rest[4..]),
        Some(rest) if drive(rest) => rest.to_owned(),
        _ => text.to_owned(),
    }
}

/// A character as a message shows it (spec §9): control, bidirectional and
/// line-separator characters as `\u{…}`, in uppercase hex as the canonical
/// form writes them (spec §12).
fn escape(c: char) -> String {
    let bidi = matches!(c, '\u{61c}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}');
    match c.is_control() || bidi || matches!(c, '\u{2028}' | '\u{2029}') {
        true => format!("\\u{{{:X}}}", c as u32),
        false => c.to_string(),
    }
}

fn var(key: &str) -> Result<String> {
    let reason = format!("{key} is not set: haus-fmt-build runs in a build script");
    env::var(key).map_err(|_| Error::new(ErrorCode::ImportUnavailable, reason))
}

#[cfg(test)]
mod tests {
    use super::{quote, quote_string, without_verbatim};

    /// Text from the input is escaped, and cut before what is read of it (spec §9, item 2).
    #[test]
    fn quoted_text_is_escaped_and_cut() {
        assert_eq!(quote("a\u{202E}\u{2028}\u{7F}\u{9B}"), "a\\u{202E}\\u{2028}\\u{7F}\\u{9B}");
        assert_eq!(quote_string("a \"b\"\\\n\u{202E}\u{1}"), r#""a \"b\"\\\n\u{202E}\u{1}""#);
        assert_eq!(quote_string(&"k ".repeat(19)), format!("\"{}\"", "k ".repeat(19)));
        assert_eq!(quote_string(&"k ".repeat(20)), format!("\"{}…", "k ".repeat(19)));
        // An escape is never split.
        assert_eq!(quote_string(&"\u{202E}".repeat(9)), format!("\"{}…", "\\u{202E}".repeat(4)));
        for text in ["\u{202E}", "\"", "a", "\n", "漢"] {
            let long = text.repeat(1 << 20);
            for shown in [quote(&long), quote_string(&long)] {
                let n = shown.chars().count();
                assert!((32..=40).contains(&n) && shown.ends_with('…'), "{shown}");
            }
        }
    }

    /// Real paths on Windows, as messages show them (tested on every platform).
    #[test]
    fn windows_paths_without_verbatim() {
        let cases = [
            (r"\\?\C:\Users\runneradmin\app\x.schema.haus", r"C:\Users\runneradmin\app\x.schema.haus"),
            (r"\\?\d:\", r"d:\"),
            (r"\\?\UNC\host\share\app", r"\\host\share\app"),
            (r"\\?\unc\host\share", r"\\host\share"),
            // Not a drive or a share: kept.
            (r"\\?\Volume{0b1c}\app", r"\\?\Volume{0b1c}\app"),
            (r"\\?\1:\app", r"\\?\1:\app"),
            (r"\\?\", r"\\?\"),
            // Not verbatim: kept.
            (r"C:\app", r"C:\app"),
            (r"\\host\share\app", r"\\host\share\app"),
            ("/tmp/app", "/tmp/app"),
        ];
        for (path, shown) in cases {
            assert_eq!(without_verbatim(path), shown, "{path}");
        }
    }
}
