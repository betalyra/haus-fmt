//! The canonical form (haus/_canonical.py) and the value writers
//! (haus/_writers.py), of the package's Value objects, read where
//! they are. Each is a port of the pure code, which stays the reference:
//! every function here returns None where the pure code raises (a value
//! changed after it was built, `value-changed`), or where it meets anything
//! but a value as the constructors build it; the caller then runs the pure
//! code, which says what is wrong.

use crate::model::{Depth, Model, Obj, View, dict_fields, dict_len, tuple_item, tuple_len};
use std::borrow::Cow;
use std::cell::Cell;
use std::fmt::Write as _;

/// The deepest value written here: the deepest a parser makes (haus.MAX_SUPPORTED_DEPTH).
const MAX_DEPTH: u64 = 512;

// ── text ─────────────────────────────────────────────────────

/// The next character at or after byte `from` that a written string escapes
/// (spec §11, §12; `ESCAPED` in haus/_scan.py): a quote, a backslash, a
/// control (C0, DEL, C1), a bidi control or U+2028 / U+2029. Its offset,
/// code point and length in bytes.
#[inline]
fn next_escaped(s: &str, from: usize) -> Option<(usize, u32, usize)> {
    let b = s.as_bytes();
    let mut i = from;
    while i < b.len() {
        match b[i] {
            c @ (b'"' | b'\\' | 0x00..=0x1f | 0x7f) => return Some((i, u32::from(c), 1)),
            0xC2 if matches!(b.get(i + 1), Some(0x80..=0x9f)) => {
                return Some((i, u32::from(b[i + 1]), 2));
            }
            0xE2 => {
                if let (Some(&b1), Some(&b2)) = (b.get(i + 1), b.get(i + 2))
                    && ((b1 == 0x80 && (0xA8..=0xAE).contains(&b2))
                        || (b1 == 0x81 && (0xA6..=0xA9).contains(&b2)))
                {
                    return Some((
                        i,
                        0x2000 + ((u32::from(b1) & 0x3f) << 6) + (u32::from(b2) & 0x3f),
                        3,
                    ));
                }
                i += 1;
            }
            _ => i += 1,
        }
    }
    None
}

/// How a written string spells an escaped character.
fn escape(cp: u32, out: &mut String) {
    match cp {
        0x22 => out.push_str("\\\""),
        0x5c => out.push_str("\\\\"),
        0x0a => out.push_str("\\n"),
        0x0d => out.push_str("\\r"),
        0x09 => out.push_str("\\t"),
        _ => {
            let _ = write!(out, "\\u{{{cp:X}}}");
        }
    }
}

/// The length of that spelling, in characters.
fn escape_width(cp: u32) -> i64 {
    match cp {
        0x22 | 0x5c | 0x0a | 0x0d | 0x09 => 2,
        _ => 4 + i64::from((32 - cp.leading_zeros()).div_ceil(4).max(1) as u8),
    }
}

/// A `"…"` string with the minimal escapes, the rest as `\u{…}` in uppercase hex (`quote` in haus/_scan.py).
pub(crate) fn quote(s: &str, out: &mut String) {
    out.reserve(s.len() + 2);
    out.push('"');
    let mut run = 0;
    while let Some((at, cp, w)) = next_escaped(s, run) {
        out.push_str(&s[run..at]);
        escape(cp, out);
        run = at + w;
    }
    out.push_str(&s[run..]);
    out.push('"');
}

/// The number of characters (code points) in a text.
#[inline]
pub(crate) fn chars(s: &str) -> i64 {
    if s.is_ascii() {
        return s.len() as i64;
    }
    s.bytes().filter(|&b| (b as i8) >= -0x40).count() as i64
}

/// The length of `quote(s)` in characters, without writing it.
fn quoted_width(s: &str) -> i64 {
    let mut w = 2 + chars(s);
    let mut run = 0;
    while let Some((at, cp, n)) = next_escaped(s, run) {
        w += escape_width(cp) - 1;
        run = at + n;
    }
    w
}

/// Whether a key is written bare: `[a-z_][A-Za-z0-9_]*`.
fn is_bare(k: &str) -> bool {
    let b = k.as_bytes();
    matches!(b.first(), Some(b'a'..=b'z' | b'_'))
        && b.iter().all(|c| c.is_ascii_alphanumeric() || *c == b'_')
}

/// A key bare if it can be, else quoted (`key_text` in haus/_scan.py).
fn key_text(k: &str, out: &mut String) {
    if is_bare(k) {
        out.push_str(k)
    } else {
        quote(k, out)
    }
}

/// Its length in characters.
fn key_width(k: &str) -> i64 {
    if is_bare(k) {
        k.len() as i64
    } else {
        quoted_width(k)
    }
}

/// Bytes as `x"…"`, two lowercase hex digits each.
fn hex(b: &[u8], out: &mut String) {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    out.reserve(2 * b.len() + 3);
    out.push_str("x\"");
    for &x in b {
        out.push(char::from(DIGITS[usize::from(x >> 4)]));
        out.push(char::from(DIGITS[usize::from(x & 0xF)]));
    }
    out.push('"');
}

// ── the canonical form ───────────────────────────────────────

/// What is left to write of an open container.
enum Open<'a> {
    Items {
        t: Obj,
        i: usize,
        n: usize,
        close: char,
    },
    Fields {
        f: Vec<(&'a str, Obj)>,
        i: usize,
        close: char,
    },
}

/// The canonical form of a value (spec §12), as `canonical_at` in
/// haus/_canonical.py writes it: with a stack of the open containers, so any
/// depth works, and None where it raises `value-changed`, for a value that has
/// another length than when it was built.
pub(crate) unsafe fn canonical(m: &Model, root: Obj) -> Option<String> {
    unsafe {
        let (depth, length) = m.shape(root)?;
        // A character takes at most 4 bytes. One that contains itself writes more and more.
        let most = usize::try_from(length)
            .unwrap_or(usize::MAX)
            .saturating_mul(4);
        // The fields it can have, each a character at least: one that contains itself would hold its sorted fields
        // again at each level.
        let mut room = usize::try_from(length).unwrap_or(usize::MAX);
        let mut out = String::new();
        let mut stack: Vec<Open<'_>> = Vec::new();
        let mut next = Some(root);
        loop {
            if let Some(v) = next.take() {
                match m.view(v)? {
                    View::String(s) => quote(s, &mut out),
                    View::Number(t) => out.push_str(t),
                    View::Bytes(b) => hex(b, &mut out),
                    View::Array(t) => {
                        out.push('[');
                        stack.push(Open::Items {
                            t,
                            i: 0,
                            n: tuple_len(t),
                            close: ']',
                        });
                    }
                    View::Record(d) => {
                        out.push('{');
                        stack.push(Open::Fields {
                            f: sorted_fields(d, &mut room)?,
                            i: 0,
                            close: '}',
                        });
                    }
                    View::Variant(tag, args) => {
                        out.push_str(tag);
                        let n = tuple_len(args);
                        if n == 1 && m.is_record(tuple_item(args, 0)) {
                            let View::Record(d) = m.view(tuple_item(args, 0))? else {
                                return None;
                            };
                            out.push('{');
                            stack.push(Open::Fields {
                                f: sorted_fields(d, &mut room)?,
                                i: 0,
                                close: '}',
                            });
                        } else if n > 0 {
                            out.push('(');
                            stack.push(Open::Items {
                                t: args,
                                i: 0,
                                n,
                                close: ')',
                            });
                        }
                    }
                }
            }
            if out.len() > most {
                return None;
            }
            let Some(top) = stack.last_mut() else {
                return as_built(depth, length, chars(&out) as u64).then_some(out);
            };
            match top {
                Open::Items { t, i, n, close } => {
                    if *i < *n {
                        if *i > 0 {
                            out.push(',');
                        }
                        next = Some(tuple_item(*t, *i));
                        *i += 1;
                    } else {
                        out.push(*close);
                        stack.pop();
                    }
                }
                Open::Fields { f, i, close } => {
                    if let Some(&(k, v)) = f.get(*i) {
                        if *i > 0 {
                            out.push(',');
                        }
                        key_text(k, &mut out);
                        out.push(':');
                        next = Some(v);
                        *i += 1;
                    } else {
                        out.push(*close);
                        stack.pop();
                    }
                }
            }
        }
    }
}

/// Whether a value whose canonical form has `now` characters has the length it recorded.
fn as_built(depth: Depth, length: u64, now: u64) -> bool {
    match depth {
        Depth::Exactly(_) => now == length,
        Depth::AtMost(_) => now <= length,
    }
}

/// The fields of a dict in key order: code point order, which is the order of the UTF-8 bytes. They are
/// taken from `room`; None if it hasn't so many.
unsafe fn sorted_fields<'a>(d: Obj, room: &mut usize) -> Option<Vec<(&'a str, Obj)>> {
    *room = room.checked_sub(unsafe { dict_len(d) })?;
    let mut f = unsafe { dict_fields(d)? };
    f.sort_unstable_by(|a, b| a.0.cmp(b.0));
    Some(f)
}

// ── the value writers: a tree, then a printer (haus/_writers.py) ──

#[derive(Clone, Copy, PartialEq, Eq)]
enum Form {
    Bare,
    Braces,
    Parens,
}

enum Kind<'a> {
    /// A string's value.
    String(&'a str),
    /// A number's or byte string's spelling.
    Text(Cow<'a, str>),
    Array,
    Record,
    Variant(&'a str, Form),
}

struct Node<'a> {
    kind: Kind<'a>,
    /// The fields of a record (also a record payload), elements of an array, arguments of a payload.
    items: Vec<Item<'a>>,
    /// Memo of the width on one line: 0 unknown, -1 never on one line, else the width + 1.
    iw: Cell<i64>,
    /// Memo of the scalar width on one line: 0 unknown, -1 not a scalar, else the width + 1.
    sw: Cell<i64>,
}

struct Item<'a> {
    key: Option<&'a str>,
    node: Node<'a>,
}

impl<'a> Node<'a> {
    fn new(kind: Kind<'a>, items: Vec<Item<'a>>) -> Self {
        Node {
            kind,
            items,
            iw: Cell::new(0),
            sw: Cell::new(0),
        }
    }
}

/// The tree of one top-level value: it checks nothing but the safety net,
/// the length and the levels the value had when it was built.
struct Tree<'m> {
    m: &'m Model,
    /// The characters of the canonical form of what is in the tree.
    count: u64,
    /// Those the value may have.
    length: u64,
    max_depth: u64,
}

impl<'m> Tree<'m> {
    fn count(&mut self, characters: i64) -> Option<()> {
        self.count += characters as u64;
        (self.count <= self.length).then_some(())
    }

    fn enter(&self, depth: u64) -> Option<()> {
        (depth < self.max_depth).then_some(())
    }

    unsafe fn node<'a>(&mut self, v: Obj, depth: u64) -> Option<Node<'a>> {
        unsafe {
            Some(match self.m.view(v)? {
                View::String(s) => {
                    self.count(quoted_width(s))?;
                    Node::new(Kind::String(s), Vec::new())
                }
                View::Number(t) => {
                    self.count(chars(t))?;
                    Node::new(Kind::Text(Cow::Borrowed(t)), Vec::new())
                }
                View::Bytes(b) => {
                    self.count(2 * b.len() as i64 + 3)?;
                    let mut s = String::new();
                    hex(b, &mut s);
                    Node::new(Kind::Text(Cow::Owned(s)), Vec::new())
                }
                View::Array(t) => {
                    self.enter(depth)?;
                    Node::new(Kind::Array, self.sequence(t, depth)?)
                }
                View::Record(d) => {
                    self.enter(depth)?;
                    Node::new(Kind::Record, self.fields(d, depth)?)
                }
                View::Variant(tag, args) => {
                    self.count(chars(tag))?;
                    let n = tuple_len(args);
                    if n == 0 {
                        return Some(Node::new(Kind::Variant(tag, Form::Bare), Vec::new()));
                    }
                    self.enter(depth)?;
                    let first = tuple_item(args, 0);
                    if n == 1 && self.m.is_record(first) {
                        // `Tag { … }`: the record is the payload's one level.
                        let View::Record(d) = self.m.view(first)? else {
                            return None;
                        };
                        Node::new(Kind::Variant(tag, Form::Braces), self.fields(d, depth)?)
                    } else {
                        Node::new(
                            Kind::Variant(tag, Form::Parens),
                            self.sequence(args, depth)?,
                        )
                    }
                }
            })
        }
    }

    unsafe fn sequence<'a>(&mut self, t: Obj, depth: u64) -> Option<Vec<Item<'a>>> {
        unsafe {
            let n = tuple_len(t);
            self.count(n.max(1) as i64 + 1)?;
            (0..n)
                .map(|i| {
                    Some(Item {
                        key: None,
                        node: self.node(tuple_item(t, i), depth + 1)?,
                    })
                })
                .collect()
        }
    }

    unsafe fn fields<'a>(&mut self, d: Obj, depth: u64) -> Option<Vec<Item<'a>>> {
        unsafe {
            let f = dict_fields(d)?;
            let keys: i64 = f.iter().map(|(k, _)| key_width(k) + 1).sum();
            self.count(f.len().max(1) as i64 + 1 + keys)?;
            f.into_iter()
                .map(|(k, v)| {
                    Some(Item {
                        key: Some(k),
                        node: self.node(v, depth + 1)?,
                    })
                })
                .collect()
        }
    }
}

/// The layout and options of `stringify_all` (haus/_writers.py).
pub(crate) struct Options {
    /// Pretty, else compact or minimised.
    pub(crate) pretty: bool,
    pub(crate) minimised: bool,
    pub(crate) indent: usize,
    pub(crate) width: i64,
    pub(crate) stream: bool,
    /// The limit of pretty text (spec §11, "Sizes").
    pub(crate) max_text_length: usize,
    /// Line breaks and commas after the values; without them, it is one value.
    pub(crate) file: bool,
}

/// Values written in a layout (`stringify_all`, `stringify`), or None where the pure
/// code raises (`value-changed`, `text-too-long`) or meets anything but a value.
pub(crate) unsafe fn stringify(m: &Model, values: Obj, o: &Options) -> Option<String> {
    unsafe {
        let n = tuple_len(values);
        let mut items = Vec::with_capacity(n);
        for i in 0..n {
            let v = tuple_item(values, i);
            let (depth, length) = m.shape(v)?;
            let mut tree = Tree {
                m,
                count: 0,
                length,
                max_depth: depth.most(),
            };
            if tree.max_depth > MAX_DEPTH {
                return None;
            }
            items.push(Item {
                key: None,
                node: tree.node(v, 0)?,
            });
            if !as_built(depth, length, tree.count) {
                return None;
            }
        }
        let mut p = Printer {
            out: String::new(),
            indent: o.indent,
            width: o.width,
            stream: o.stream,
            minimised: o.minimised,
            indents: Vec::new(),
            limit: if o.pretty {
                o.max_text_length
            } else {
                usize::MAX
            },
            start: 0,
        };
        if !o.file {
            let [item] = items.as_slice() else {
                return None;
            };
            if o.pretty {
                p.value(&item.node, 0, 0, 0)
            } else {
                p.compact(&item.node)
            }
        } else if o.pretty {
            p.pretty(&items)
        } else {
            p.lines(&items)
        }
        p.fits().then_some(p.out)
    }
}

/// Writes a tree in a layout (`_Writer` in haus/_writers.py).
struct Printer {
    out: String,
    indent: usize,
    width: i64,
    stream: bool,
    minimised: bool,
    indents: Vec<String>,
    /// The most characters from `start` on.
    limit: usize,
    /// Where in `out` the text begins that the limit is for: that of all, or of one item of a stream.
    start: usize,
}

impl Printer {
    /// Compact and minimised: each top-level item on its line, with a comma after each in a stream.
    fn lines(&mut self, items: &[Item<'_>]) {
        let end = if self.stream || items.len() > 1 {
            ",\n"
        } else {
            "\n"
        };
        for item in items {
            self.compact(&item.node);
            self.out.push_str(end);
        }
    }

    fn pretty(&mut self, items: &[Item<'_>]) {
        let stream = self.stream || items.len() > 1;
        let mut multiline = false;
        for (i, item) in items.iter().enumerate() {
            // A blank line after an item that took more than one line.
            if i > 0 && multiline {
                self.out.push('\n');
            }
            let from = self.out.len();
            self.value(&item.node, 0, 0, i64::from(stream));
            multiline = stream && self.out[from..].contains('\n');
            if self.stream && !self.fits() {
                return;
            }
            if stream {
                self.out.push(',');
            }
            if self.stream {
                self.start = self.out.len();
            }
            self.out.push('\n');
        }
    }

    /// Whether the text from `start` on is within the limit.
    fn fits(&self) -> bool {
        let text = &self.out[self.start..];
        text.len() <= self.limit || chars(text) as usize <= self.limit
    }

    /// Whether it is over it whatever is in it, as a character takes at most 4 bytes: nothing more is written then.
    fn is_over(&self) -> bool {
        (self.out.len() - self.start) / 4 > self.limit
    }

    /// The indentation of `level`.
    fn pad(&mut self, level: usize) -> &str {
        while self.indents.len() <= level {
            let n = self.indents.len() * self.indent;
            self.indents.push(" ".repeat(n));
        }
        &self.indents[level]
    }

    fn push_pad(&mut self, level: usize) -> i64 {
        self.pad(level);
        let pad = &self.indents[level];
        self.out.push_str(pad);
        pad.len() as i64
    }

    /// An entry of a container on its line(s).
    fn entry(&mut self, item: &Item<'_>, level: usize) {
        if self.is_over() {
            return;
        }
        let mut col = self.push_pad(level);
        if let Some(k) = item.key {
            key_text(k, &mut self.out);
            self.out.push_str(": ");
            col += key_width(k) + 2;
        }
        self.value(&item.node, level, col, 1);
        self.out.push_str(",\n");
    }

    /// A value in the pretty layout, at column `col`, with `suffix` characters after it on its last line.
    fn value(&mut self, n: &Node<'_>, level: usize, col: i64, suffix: i64) {
        match &n.kind {
            Kind::String(s) if s.contains('\n') => self.block_string(s, level),
            Kind::Record => self.container('{', '}', n, level),
            Kind::Array => {
                if !n.items.is_empty() {
                    let w = inline_width(n);
                    if w >= 0 && col.saturating_add(w).saturating_add(suffix) <= self.width {
                        self.compact(n);
                        return;
                    }
                }
                self.container('[', ']', n, level);
            }
            Kind::Variant(tag, Form::Bare) => self.out.push_str(tag),
            Kind::Variant(tag, Form::Braces) => {
                self.out.push_str(tag);
                self.out.push(' ');
                self.container('{', '}', n, level);
            }
            Kind::Variant(tag, Form::Parens) => {
                let w = inline_width(n);
                if w >= 0 && col.saturating_add(w).saturating_add(suffix) <= self.width {
                    self.compact(n);
                } else {
                    self.out.push_str(tag);
                    self.container('(', ')', n, level);
                }
            }
            _ => self.scalar(n),
        }
    }

    /// A record, array or payload, one entry per line.
    fn container(&mut self, open: char, close: char, n: &Node<'_>, level: usize) {
        self.out.push(open);
        if n.items.is_empty() {
            self.out.push(close);
            return;
        }
        self.out.push('\n');
        for item in &n.items {
            self.entry(item, level + 1);
        }
        self.push_pad(level);
        self.out.push(close);
    }

    /// A number, byte string or string on one line.
    fn scalar(&mut self, n: &Node<'_>) {
        match &n.kind {
            Kind::String(s) => quote(s, &mut self.out),
            Kind::Text(t) => self.out.push_str(t),
            _ => {}
        }
    }

    /// A value on one line, with the spacing of the compact layout or of the minimised one.
    fn compact(&mut self, n: &Node<'_>) {
        match &n.kind {
            Kind::Record => self.compact_fields(n),
            Kind::Array => self.compact_items('[', ']', n),
            Kind::Variant(tag, Form::Bare) => self.out.push_str(tag),
            Kind::Variant(tag, Form::Braces) => {
                self.out.push_str(tag);
                if !self.minimised {
                    self.out.push(' ');
                }
                self.compact_fields(n);
            }
            Kind::Variant(tag, Form::Parens) => {
                self.out.push_str(tag);
                self.compact_items('(', ')', n);
            }
            _ => self.scalar(n),
        }
    }

    fn compact_items(&mut self, open: char, close: char, n: &Node<'_>) {
        self.out.push(open);
        let comma = if self.minimised { "," } else { ", " };
        for (i, item) in n.items.iter().enumerate() {
            if i > 0 {
                self.out.push_str(comma);
            }
            self.compact(&item.node);
        }
        self.out.push(close);
    }

    fn compact_fields(&mut self, n: &Node<'_>) {
        if n.items.is_empty() {
            self.out.push_str("{}");
            return;
        }
        let tight = self.minimised;
        self.out.push_str(if tight { "{" } else { "{ " });
        for (i, item) in n.items.iter().enumerate() {
            if i > 0 {
                self.out.push_str(if tight { "," } else { ", " });
            }
            key_text(item.key.unwrap_or_default(), &mut self.out);
            self.out.push_str(if tight { ":" } else { ": " });
            self.compact(&item.node);
        }
        self.out.push_str(if tight { "}" } else { " }" });
    }

    /// A string with line feeds as a `"""` block string, its content one level deeper than the entry.
    fn block_string(&mut self, s: &str, level: usize) {
        self.out.push_str("\"\"\"\n");
        for line in s.split('\n') {
            if self.is_over() {
                return;
            }
            if !line.is_empty() {
                self.push_pad(level + 1);
                block_line(line, &mut self.out);
            }
            self.out.push('\n');
        }
        self.push_pad(level + 1);
        self.out.push_str("\"\"\"");
    }
}

/// The width of a value on one line, as compact writes it, or -1 if pretty never writes it on one
/// line: it holds a non-empty record, a non-scalar array, or a multi-line string. Measured once per node.
fn inline_width(n: &Node<'_>) -> i64 {
    if n.iw.get() == 0 {
        n.iw.set(measure(n).saturating_add(1));
    }
    (n.iw.get() - 1).max(-1)
}

/// The width of a scalar value on one line, or -1 if it is not a scalar (any record, any array,
/// any record variant, or a multi-line string). Measured once per node.
fn scalar_width(n: &Node<'_>) -> i64 {
    if n.sw.get() == 0 {
        n.sw.set(measure_scalar(n).saturating_add(1));
    }
    (n.sw.get() - 1).max(-1)
}

fn measure_scalar(n: &Node<'_>) -> i64 {
    match &n.kind {
        Kind::String(s) => {
            if s.contains('\n') {
                -1
            } else {
                quoted_width(s)
            }
        }
        Kind::Text(t) => chars(t),
        Kind::Record | Kind::Array | Kind::Variant(_, Form::Braces) => -1,
        Kind::Variant(tag, Form::Bare) => chars(tag),
        Kind::Variant(tag, Form::Parens) => {
            let mut w = chars(tag) + 2 * n.items.len() as i64;
            for item in &n.items {
                let a = scalar_width(&item.node);
                if a < 0 {
                    return -1;
                }
                w = w.saturating_add(a);
            }
            w
        }
    }
}

fn measure(n: &Node<'_>) -> i64 {
    match &n.kind {
        Kind::String(s) => {
            if s.contains('\n') {
                -1
            } else {
                quoted_width(s)
            }
        }
        Kind::Text(t) => chars(t),
        Kind::Record => {
            if n.items.is_empty() {
                2
            } else {
                -1
            }
        }
        Kind::Array => {
            if n.items.is_empty() {
                return 2;
            }
            let mut w = 2 * n.items.len() as i64;
            for item in &n.items {
                let a = scalar_width(&item.node);
                if a < 0 {
                    return -1;
                }
                w = w.saturating_add(a);
            }
            w
        }
        Kind::Variant(tag, Form::Bare) => chars(tag),
        Kind::Variant(tag, Form::Braces) => {
            if n.items.is_empty() {
                chars(tag) + 3
            } else {
                -1
            }
        }
        Kind::Variant(tag, Form::Parens) => {
            let mut w = chars(tag) + 2 * n.items.len() as i64;
            for item in &n.items {
                let a = inline_width(&item.node);
                if a < 0 {
                    return -1;
                }
                w = w.saturating_add(a);
            }
            w
        }
    }
}

/// One content line of a block string (`_block_line` in haus/_format.py): a backslash, a carriage
/// return, controls but the tab, bidi controls, the line separators and a quote followed by two
/// more are escaped, and the last character too if it is a space or tab, so that no line ends in one.
fn block_line(line: &str, out: &mut String) {
    let start = out.len();
    let b = line.as_bytes();
    let mut run = 0;
    let mut i = 0;
    while i < b.len() {
        let (cp, w) = match b[i] {
            c @ (b'\\' | b'\r' | 0x00..=0x08 | 0x0a..=0x1f | 0x7f) => (u32::from(c), 1),
            b'"' if b.get(i + 1) == Some(&b'"') && b.get(i + 2) == Some(&b'"') => (0x22, 1),
            0xC2 if matches!(b.get(i + 1), Some(0x80..=0x9f)) => (u32::from(b[i + 1]), 2),
            0xE2 => match (b.get(i + 1), b.get(i + 2)) {
                (Some(&b1), Some(&b2))
                    if (b1 == 0x80 && (0xA8..=0xAE).contains(&b2))
                        || (b1 == 0x81 && (0xA6..=0xA9).contains(&b2)) =>
                {
                    (
                        0x2000 + ((u32::from(b1) & 0x3f) << 6) + (u32::from(b2) & 0x3f),
                        3,
                    )
                }
                _ => {
                    i += 1;
                    continue;
                }
            },
            _ => {
                i += 1;
                continue;
            }
        };
        out.push_str(&line[run..i]);
        match cp {
            0x5c => out.push_str("\\\\"),
            0x0d => out.push_str("\\r"),
            0x22 => out.push_str("\\\""),
            _ => {
                let _ = write!(out, "\\u{{{cp:X}}}");
            }
        }
        i += w;
        run = i;
    }
    out.push_str(&line[run..]);
    if out.len() > start {
        if out.ends_with(' ') {
            out.pop();
            out.push_str("\\u{20}");
        } else if out.ends_with('\t') {
            out.pop();
            out.push_str("\\t");
        }
    }
}
