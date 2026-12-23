//! The canonical form (haus/_canonical.py) and the value writers
//! (haus/_format.py, `stringify`), of the package's Value objects, read where
//! they are. Each is a port of the pure code, which stays the reference:
//! every function here returns None where the pure code raises (a value
//! changed after it was built, `value-changed`), or where it meets anything
//! but a value as the constructors build it; the caller then runs the pure
//! code, which says what is wrong.

use crate::model::{Model, Obj, View, dict_fields, tuple_item, tuple_len};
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
            0xC2 if matches!(b.get(i + 1), Some(0x80..=0x9f)) => return Some((i, u32::from(b[i + 1]), 2)),
            0xE2 => {
                if let (Some(&b1), Some(&b2)) = (b.get(i + 1), b.get(i + 2))
                    && ((b1 == 0x80 && (0xA8..=0xAE).contains(&b2)) || (b1 == 0x81 && (0xA6..=0xA9).contains(&b2)))
                {
                    return Some((i, 0x2000 + ((u32::from(b1) & 0x3f) << 6) + (u32::from(b2) & 0x3f), 3));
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
fn chars(s: &str) -> i64 {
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

/// A key bare if it can be (`[a-z_][A-Za-z0-9_]*`), else quoted (`key_text` in haus/_scan.py).
fn key_text(k: &str, out: &mut String) {
    let b = k.as_bytes();
    let bare =
        matches!(b.first(), Some(b'a'..=b'z' | b'_')) && b.iter().all(|c| c.is_ascii_alphanumeric() || *c == b'_');
    if bare { out.push_str(k) } else { quote(k, out) }
}

fn key_width(k: &str) -> i64 {
    let mut s = String::new();
    key_text(k, &mut s);
    chars(&s)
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
    Items { t: Obj, i: usize, n: usize, close: char },
    Fields { f: Vec<(&'a str, Obj)>, i: usize, close: char },
}

/// The canonical form of a value (spec §12), as `canonical_at` in
/// haus/_canonical.py writes it: with a stack of the open containers, so any
/// depth works, and None where it raises `value-changed` (the values counted
/// a container's children at a time, beyond the size recorded when it was built).
pub(crate) unsafe fn canonical(m: &Model, root: Obj) -> Option<String> {
    unsafe {
        let max_nodes = m.size_of(root)?;
        let mut nodes: u64 = 1;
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
                        let n = tuple_len(t);
                        nodes += n as u64;
                        if nodes > max_nodes {
                            return None;
                        }
                        out.push('[');
                        stack.push(Open::Items { t, i: 0, n, close: ']' });
                    }
                    View::Record(d) => {
                        let f = sorted_fields(d)?;
                        nodes += f.len() as u64;
                        if nodes > max_nodes {
                            return None;
                        }
                        out.push('{');
                        stack.push(Open::Fields { f, i: 0, close: '}' });
                    }
                    View::Variant(tag, args) => {
                        out.push_str(tag);
                        let n = tuple_len(args);
                        if n == 1 && m.is_record(tuple_item(args, 0)) {
                            let View::Record(d) = m.view(tuple_item(args, 0))? else { return None };
                            let f = sorted_fields(d)?;
                            nodes += 1 + f.len() as u64; // the record, and its field values
                            if nodes > max_nodes {
                                return None;
                            }
                            out.push('{');
                            stack.push(Open::Fields { f, i: 0, close: '}' });
                        } else if n > 0 {
                            nodes += n as u64;
                            if nodes > max_nodes {
                                return None;
                            }
                            out.push('(');
                            stack.push(Open::Items { t: args, i: 0, n, close: ')' });
                        }
                    }
                }
            }
            let Some(top) = stack.last_mut() else { return Some(out) };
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

/// The fields of a dict in key order: code point order, which is the order of the UTF-8 bytes.
unsafe fn sorted_fields<'a>(d: Obj) -> Option<Vec<(&'a str, Obj)>> {
    let mut f = unsafe { dict_fields(d)? };
    f.sort_unstable_by(|a, b| a.0.cmp(b.0));
    Some(f)
}

// ── the value writers: a tree, then a printer (haus/_format.py) ──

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
        Node { kind, items, iw: Cell::new(0), sw: Cell::new(0) }
    }
}

/// The tree of one top-level value (`_Builder` in haus/_format.py): it
/// checks nothing but the safety net, the values and levels the value had
/// when it was built.
struct Tree<'m> {
    m: &'m Model,
    nodes: u64,
    max_nodes: u64,
    max_depth: u64,
}

impl<'m> Tree<'m> {
    fn count(&mut self, n: usize) -> Option<()> {
        self.nodes += n as u64;
        (self.nodes <= self.max_nodes).then_some(())
    }

    fn enter(&self, depth: u64) -> Option<()> {
        (depth < self.max_depth).then_some(())
    }

    unsafe fn node<'a>(&mut self, v: Obj, depth: u64) -> Option<Node<'a>> {
        unsafe {
            Some(match self.m.view(v)? {
                View::String(s) => Node::new(Kind::String(s), Vec::new()),
                View::Number(t) => Node::new(Kind::Text(Cow::Borrowed(t)), Vec::new()),
                View::Bytes(b) => {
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
                    let n = tuple_len(args);
                    if n == 0 {
                        return Some(Node::new(Kind::Variant(tag, Form::Bare), Vec::new()));
                    }
                    self.enter(depth)?;
                    let first = tuple_item(args, 0);
                    if n == 1 && self.m.is_record(first) {
                        // `Tag { … }`: the record is the payload's one level, and one value written.
                        self.count(1)?;
                        let View::Record(d) = self.m.view(first)? else { return None };
                        Node::new(Kind::Variant(tag, Form::Braces), self.fields(d, depth)?)
                    } else {
                        Node::new(Kind::Variant(tag, Form::Parens), self.sequence(args, depth)?)
                    }
                }
            })
        }
    }

    unsafe fn sequence<'a>(&mut self, t: Obj, depth: u64) -> Option<Vec<Item<'a>>> {
        unsafe {
            let n = tuple_len(t);
            self.count(n)?;
            (0..n).map(|i| Some(Item { key: None, node: self.node(tuple_item(t, i), depth + 1)? })).collect()
        }
    }

    unsafe fn fields<'a>(&mut self, d: Obj, depth: u64) -> Option<Vec<Item<'a>>> {
        unsafe {
            let f = dict_fields(d)?;
            self.count(f.len())?;
            f.into_iter().map(|(k, v)| Some(Item { key: Some(k), node: self.node(v, depth + 1)? })).collect()
        }
    }
}

/// The layout and options of `stringify_all` (haus/_format.py).
pub(crate) struct Options {
    /// Pretty, else compact or minimised.
    pub(crate) pretty: bool,
    pub(crate) minimised: bool,
    pub(crate) indent: usize,
    pub(crate) width: i64,
    pub(crate) stream: bool,
}

/// Values written as a file in a layout (`stringify_all`, through `_written`), or None where the pure
/// code raises (`value-changed`) or meets anything but a value.
pub(crate) unsafe fn stringify(m: &Model, values: Obj, o: &Options) -> Option<String> {
    unsafe {
        let n = tuple_len(values);
        let mut items = Vec::with_capacity(n);
        for i in 0..n {
            let v = tuple_item(values, i);
            let mut tree = Tree { m, nodes: 0, max_nodes: m.size_of(v)?, max_depth: m.depth_of(v)? };
            if tree.max_depth > MAX_DEPTH {
                return None;
            }
            tree.count(1)?;
            items.push(Item { key: None, node: tree.node(v, 0)? });
        }
        let mut p = Printer {
            out: String::new(),
            indent: o.indent,
            width: o.width,
            stream: o.stream,
            minimised: o.minimised,
            indents: Vec::new(),
        };
        if o.pretty {
            p.pretty(&items)
        } else {
            p.lines(&items)
        }
        Some(p.out)
    }
}

/// Writes a tree in a layout (`_Printer` in haus/_format.py, for trees without comments).
struct Printer {
    out: String,
    indent: usize,
    width: i64,
    stream: bool,
    minimised: bool,
    indents: Vec<String>,
}

impl Printer {
    /// Compact and minimised: each top-level item on its line, with a comma after each in a stream.
    fn lines(&mut self, items: &[Item<'_>]) {
        let end = if self.stream || items.len() > 1 { ",\n" } else { "\n" };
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
            multiline = self.entry(item, 0, stream, stream);
        }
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

    /// An item on its line(s); with `measure`, whether its value took more than one line.
    fn entry(&mut self, item: &Item<'_>, level: usize, comma: bool, measure: bool) -> bool {
        let mut col = self.push_pad(level);
        if let Some(k) = item.key {
            key_text(k, &mut self.out);
            self.out.push_str(": ");
            col += key_width(k) + 2;
        }
        let start = self.out.len();
        self.value(&item.node, level, col, i64::from(comma));
        let multiline = measure && self.out[start..].contains('\n');
        if comma {
            self.out.push(',');
        }
        self.out.push('\n');
        multiline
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
            self.entry(item, level + 1, true, false);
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
                    if (b1 == 0x80 && (0xA8..=0xAE).contains(&b2)) || (b1 == 0x81 && (0xA6..=0xA9).contains(&b2)) =>
                {
                    (0x2000 + ((u32::from(b1) & 0x3f) << 6) + (u32::from(b2) & 0x3f), 3)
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
