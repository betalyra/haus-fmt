//! The canonical form, equality and hashing (spec §12): one exact text per
//! value, the same in every binding. Equal values (§2) have identical
//! canonical forms, so [`hash`] is the same whatever the layout, comments,
//! key order or spelling of the document the value came from.
//!
//! ```
//! let v = haus::from_str::<haus::Value>(r#"Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }"#).unwrap();
//! assert_eq!(haus::canonical(&v), r#"Order{id:255,total:19.90,"x-y":1e5}"#);
//! ```
//!
//! They are total (spec §12): every [`Value`] is a haus value, also one built
//! in code, whose constructors reject what isn't (spec §11, "Values built in
//! code"), and normalize a number literal as the parser does, so
//! `Number::new("1E+05")` hashes as the `1e5` parsed from it. They apply no
//! limit: a value parsed with larger limits than the defaults has a
//! canonical form too.
//!
//! Nor do they need the text limit (spec §7.2): a [`Value`] owns its parts, so
//! it can't share them (a DAG) or contain itself, and its canonical form is
//! linear in the memory it takes, whether it was parsed or built in code. A
//! native value whose parts are shared (`Rc`) expands when it is encoded,
//! which the encoder's text limit bounds. Writing takes a stack rather than
//! recursion, so it takes no call stack per level. [`equals`] compares the
//! values themselves, without writing them, and agrees with the canonical
//! forms (spec §12, "Computing them").

use crate::Value;
use crate::ser::{Out, Pieces, bytes, key, quote};
#[cfg(feature = "hash")]
use std::borrow::Borrow;
use std::cmp::Ordering;
use std::io;

/// The canonical form of a value (spec §12). Every value has one: an
/// integer of any size is written with all its decimal digits.
///
/// ```
/// use haus::{Number, Value};
/// let v = Value::record([("b", Value::from(Number::new("1E+05")?)), ("a", Value::variant("None", vec![])?)])?;
/// assert_eq!(haus::canonical(&v), "{a:None,b:1e5}");
/// # Ok::<(), haus::ValueError>(())
/// ```
pub fn canonical(value: &Value) -> String {
    let mut out = String::new();
    let Ok(()) = write(value, &mut out);
    out
}

/// [`canonical`], to `sink`, in pieces: the text is never held whole.
pub fn canonical_to(value: &Value, sink: impl io::Write) -> io::Result<()> {
    Pieces::write(sink, |out| write(value, out))
}

/// Whether two values are equal (spec §2): numbers by their normalized
/// literals, strings and bytes as they are, records by their keys and
/// values whatever the order of their fields, variants by tag and
/// arguments. That is exactly when their canonical forms are the same; the
/// values are compared as they are, without writing them, so this can't
/// fail and takes no call stack per level.
///
/// ```
/// let [a, b] = ["{ x: 1, y: [0x10] }", "{ y: [16], x: 1 }"].map(|t| haus::parse(t).unwrap().remove(0));
/// assert!(haus::equals(&a, &b));
/// ```
pub fn equals(a: &Value, b: &Value) -> bool {
    let mut todo = vec![(a, b)];
    while let Some((a, b)) = todo.pop() {
        let same = match (a, b) {
            (Value::Number(x), Value::Number(y)) => x == y,
            (Value::String(x), Value::String(y)) => x == y,
            (Value::Bytes(x), Value::Bytes(y)) => x == y,
            (Value::Array(x), Value::Array(y)) => same_items(x, y, &mut todo),
            (Value::Record(x), Value::Record(y)) => same_fields(x.as_slice(), y.as_slice(), &mut todo),
            (Value::Variant { tag: s, args: x }, Value::Variant { tag: t, args: y }) => {
                s == t && same_items(x, y, &mut todo)
            }
            _ => false,
        };
        if !same {
            return false;
        }
    }
    true
}

/// Whether `x` and `y` have as many items: then each pair is left to compare.
fn same_items<'a>(x: &'a [Value], y: &'a [Value], todo: &mut Vec<(&'a Value, &'a Value)>) -> bool {
    x.len() == y.len() && {
        todo.extend(x.iter().zip(y));
        true
    }
}

/// Whether two records have the same keys: then the values of each key are
/// left to compare. Keys are unique, so records whose keys are in another
/// order are compared by looking each key of `x` up in `y`: linear time
/// (sorting both was n log n, and slow on large records).
fn same_fields<'a>(x: &'a [(String, Value)], y: &'a [(String, Value)], todo: &mut Vec<(&'a Value, &'a Value)>) -> bool {
    if x.len() != y.len() {
        return false;
    }
    if x.iter().zip(y).all(|((k, _), (l, _))| k == l) {
        todo.extend(x.iter().zip(y).map(|((_, v), (_, w))| (v, w)));
        return true;
    }
    let by_key: std::collections::HashMap<&str, &'a Value> = y.iter().map(|(k, v)| (k.as_str(), v)).collect();
    x.iter().all(|(k, v)| match by_key.get(k.as_str()) {
        Some(w) => {
            todo.push((v, w));
            true
        }
        None => false,
    })
}

/// Orders values by the bytes of their canonical forms (spec §12): a total
/// order consistent with [`equals`], for sorting and ordered maps. Not
/// numeric order: `10` sorts before `9`.
///
/// ```
/// let mut vs: Vec<haus::Value> = ["9", "10", "\"a\"", "[]"].iter().map(|s| haus::from_str(s).unwrap()).collect();
/// vs.sort_by(haus::compare);
/// assert_eq!(vs.iter().map(haus::canonical).collect::<Vec<_>>(), ["\"a\"", "10", "9", "[]"]);
/// ```
pub fn compare(a: &Value, b: &Value) -> Ordering {
    canonical(a).cmp(&canonical(b))
}

/// The SHA-256 digest of the canonical form, as 64 lowercase hex digits
/// (spec §12). Needs the `hash` feature.
#[cfg(feature = "hash")]
pub fn hash(value: &Value) -> String {
    hash_all([value])
}

/// The hash of a list of values, such as a whole file (spec §12): the
/// SHA-256 digest of their canonical forms joined by `,`. A list of one value
/// hashes like the value. The items of a stream are hashed one by one with
/// [`hash`]. Takes the values or references to them, and keeps none: an
/// iterator that reads them hashes a file in the memory of its largest
/// value. Needs the `hash` feature.
///
/// ```
/// let vs = haus::parse("1, \"a\",").unwrap();
/// assert_eq!(haus::hash_all(&vs[..1]), haus::hash(&vs[0]));
/// let read = haus::stream::values("1, \"a\",".as_bytes()).map_while(Result::ok);
/// assert_eq!(haus::hash_all(read), haus::hash_all(&vs));
/// ```
#[cfg(feature = "hash")]
pub fn hash_all<V: Borrow<Value>>(values: impl IntoIterator<Item = V>) -> String {
    use sha2::{Digest, Sha256};
    let mut sha = Sha256::new();
    for (i, v) in values.into_iter().enumerate() {
        if i > 0 {
            sha.update(b",");
        }
        canonical_to(v.borrow(), &mut sha).expect("a hash takes every byte");
    }
    let mut out = String::with_capacity(64);
    let Ok(()) = crate::ser::hex(&sha.finalize(), &mut out);
    out
}

/// `v`'s canonical form, written to `out`. A stack rather than recursion,
/// so that a value nested deeper than any limit takes no call stack per
/// level; it holds the open containers, and for a record its sorted fields.
fn write<O: Out>(v: &Value, out: &mut O) -> Result<(), O::Error> {
    enum Open<'a> {
        List(std::slice::Iter<'a, Value>, &'static str),
        Record(std::vec::IntoIter<&'a (String, Value)>),
    }
    /// Fields sorted by key. `str`'s order is the order of UTF-8 bytes, which
    /// is the order of code points (spec §12).
    fn sorted(fields: &[(String, Value)]) -> Open<'_> {
        let mut sorted: Vec<&(String, Value)> = fields.iter().collect();
        sorted.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        Open::Record(sorted.into_iter())
    }
    // The containers open, each with whether nothing of it was written yet.
    let mut open: Vec<(Open, bool)> = Vec::new();
    let mut next = Some(v);
    loop {
        match next.take() {
            None => {}
            Some(Value::Number(n)) => out.text(n.as_str())?,
            Some(Value::String(s)) => quote(s, out)?,
            Some(Value::Bytes(b)) => bytes(b, out)?,
            Some(Value::Array(items)) => {
                out.text("[")?;
                open.push((Open::List(items.iter(), "]"), true));
            }
            Some(Value::Record(r)) => {
                out.text("{")?;
                open.push((sorted(r.as_slice()), true));
            }
            Some(Value::Variant { tag, args }) => {
                out.text(tag)?;
                match args.as_slice() {
                    [] => {}
                    [Value::Record(r)] => {
                        out.text("{")?;
                        open.push((sorted(r.as_slice()), true));
                    }
                    _ => {
                        out.text("(")?;
                        open.push((Open::List(args.iter(), ")"), true));
                    }
                }
            }
        }
        // The next part of the innermost container, or its end.
        let Some((container, first)) = open.last_mut() else { return Ok(()) };
        let (name, close) = match container {
            Open::List(items, close) => {
                next = items.next();
                (None, *close)
            }
            Open::Record(fields) => {
                let field = fields.next();
                next = field.map(|(_, x)| x);
                (field.map(|(k, _)| k), "}")
            }
        };
        if next.is_none() {
            out.text(close)?;
            open.pop();
            continue;
        }
        if !std::mem::take(first) {
            out.text(",")?;
        }
        if let Some(name) = name {
            key(name, out)?;
            out.text(":")?;
        }
    }
}
