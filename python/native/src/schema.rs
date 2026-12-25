//! Decoding with a schema (haus/_decode.py, `decode`), in Rust.
//!
//! The pure code builds a tree of nodes for each type of a schema. _decode.py
//! hands that tree, once per type, to [`plan`] as a list of plain tuples (its
//! `_plan_nodes`): the native plan, one entry per node, children by index (a
//! recursive type's back reference is the index of its type's node). A node
//! the plan can't express, a codec (an application's Python code), makes the
//! whole type pure.
//!
//! [`run`] decodes with a plan, from a value the Rust parser read (no Python
//! value objects are built, but for an `Any` and an unknown case of an open
//! variant, which are the parsed values) or from the package's value objects,
//! into the same host objects the pure code makes: `str`, `int`, `float`,
//! `bytes`, `bool`, tuples, dicts and the classes of haus/_host.py, its dicts
//! in the same order. Rules are checked by the rule engine, in Python, on the
//! same values, as the pure code checks them.
//!
//! It never decides an error. It counts its steps as the pure code does (spec
//! §15, "The cost of decoding"), checks the nesting, and gives up
//! (`Stop::Back`, None for the caller) on anything the pure code would
//! reject, and on anything it isn't sure of: the pure code then decodes, and
//! raises its error. So a result is always the pure code's result, and an
//! error always the pure code's error. Only an exception that isn't an
//! `Exception` (`KeyboardInterrupt`), raised by a rule, goes through.

use crate::build::{Builder, Owned, empty_tuple, filled};
use crate::model::{Class, Model, Obj, View, class, dict_len, tuple_item, tuple_len};
use crate::write::chars;
use haus::Value;
use pyo3::exceptions::{PyException, PyTypeError};
use pyo3::ffi;
use pyo3::prelude::*;
use pyo3::sync::PyOnceLock;
use pyo3::types::{PyList, PyString, PyTuple, PyType};
use std::collections::HashMap;
use std::hash::{BuildHasher, BuildHasherDefault, Hasher, RandomState};
use std::ptr;
use std::sync::Arc;

// ── the host classes ─────────────────────────────────────────

/// The classes of haus/_host.py and their slots' member descriptors.
pub(crate) struct Host {
    _keep: Vec<Py<PyAny>>,
    some: Class,
    nothing: Class,
    tagged: Class,
    unknown: Class,
    secret: Class,
    some_value: Obj,
    tagged_tag: Obj,
    tagged_payload: Obj,
    unknown_value: Obj,
    secret_value: Obj,
    uuid_cls: Py<PyAny>,
}

// As `Model`: pointers to objects `_keep` holds, used with the GIL held.
unsafe impl Send for Host {}
unsafe impl Sync for Host {}

static HOST: PyOnceLock<Host> = PyOnceLock::new();

pub(crate) fn host(py: Python<'_>) -> PyResult<&'static Host> {
    HOST.get(py)
        .ok_or_else(|| PyTypeError::new_err("haus._native: setup_schema() has not run"))
}

/// Looks up what the decoder needs of `Some`, `Nothing`, `Tagged`, `Unknown` and `Secret`, once.
pub(crate) fn setup(m: &Model, classes: [&Bound<'_, PyType>; 5]) -> PyResult<()> {
    let py = classes[0].py();
    if HOST.get(py).is_some() {
        return Ok(());
    }
    let [some, nothing, tagged, unknown, secret] = classes;
    let mut keep: Vec<Py<PyAny>> = Vec::new();
    let mut descr = |cls: &Bound<'_, PyType>, name: &str| -> PyResult<Obj> {
        let d = cls.getattr("__dict__")?.get_item(name)?;
        if unsafe { ffi::Py_TYPE(d.as_ptr()) } != m.member {
            return Err(PyTypeError::new_err(
                "haus._native: a host class's slot isn't a member descriptor",
            ));
        }
        let p = d.as_ptr();
        keep.push(d.unbind());
        Ok(p)
    };
    let some_value = descr(some, "value")?;
    let tagged_tag = descr(tagged, "tag")?;
    let tagged_payload = descr(tagged, "payload")?;
    let unknown_value = descr(unknown, "value")?;
    let secret_value = descr(secret, "_Secret__value")?;
    let uuid_cls = py.import("uuid")?.getattr("UUID")?.unbind();
    let h = Host {
        some: class(some, &mut keep)?,
        nothing: class(nothing, &mut keep)?,
        tagged: class(tagged, &mut keep)?,
        unknown: class(unknown, &mut keep)?,
        secret: class(secret, &mut keep)?,
        _keep: keep,
        some_value,
        tagged_tag,
        tagged_payload,
        unknown_value,
        secret_value,
        uuid_cls,
    };
    let _ = HOST.set(py, h);
    Ok(())
}

// ── the plan ─────────────────────────────────────────────────

/// A name and its hash, made once: the members that spreads copy share it, however long it is (spec §14,
/// "The work of loading").
#[derive(Clone)]
struct Name {
    text: Arc<str>,
    hash: u64,
}

/// The names of a plan as they are read, by the Python string that the copies share (which the plan's list keeps).
struct Reader {
    state: RandomState,
    known: HashMap<*mut ffi::PyObject, Name>,
}

impl Reader {
    fn name(&mut self, s: &Bound<'_, PyString>) -> PyResult<Name> {
        if let Some(name) = self.known.get(&s.as_ptr()) {
            return Ok(name.clone());
        }
        let text: Arc<str> = s.to_str()?.into();
        let hash = self.state.hash_one(&*text);
        let name = Name { text, hash };
        self.known.insert(s.as_ptr(), name.clone());
        Ok(name)
    }

    fn names(&self, keys: Vec<Name>) -> Names {
        let map = (keys.len() > 8).then(|| {
            let mut map = Places::with_capacity_and_hasher(keys.len(), Default::default());
            for (i, k) in keys.iter().enumerate() {
                let mut at = k.hash;
                while map.contains_key(&at) {
                    at = at.wrapping_add(1);
                }
                map.insert(at, i);
            }
            (self.state.clone(), map)
        });
        Names { keys, map }
    }
}

/// The hasher of a map whose keys are hashes already, seeded at random.
#[derive(Default)]
struct Hashed(u64);

impl Hasher for Hashed {
    fn finish(&self) -> u64 {
        self.0
    }
    fn write(&mut self, _: &[u8]) {
        unreachable!("a key is a u64")
    }
    fn write_u64(&mut self, hash: u64) {
        self.0 = hash;
    }
}

/// The index of each name, by its hash.
type Places = HashMap<u64, usize, BuildHasherDefault<Hashed>>;

/// Names (record keys, tags) to their index: a scan for a few, a map for more, from a name's hash, or the next number
/// that is free where two have the same.
struct Names {
    keys: Vec<Name>,
    map: Option<(RandomState, Places)>,
}

impl Names {
    #[inline]
    fn find(&self, k: &str) -> Option<usize> {
        let Some((state, map)) = &self.map else {
            return self.keys.iter().position(|x| &*x.text == k);
        };
        let mut at = state.hash_one(k);
        loop {
            let i = *map.get(&at)?;
            if &*self.keys[i].text == k {
                return Some(i);
            }
            at = at.wrapping_add(1);
        }
    }
}

struct Field {
    key: Py<PyString>,
    node: usize,
    optional: bool,
}

struct Rec {
    closed: bool,
    fields: Vec<Field>,
    /// How many of them aren't optional.
    required: usize,
    names: Names,
}

enum Payload {
    Unit,
    /// A record case: the index of its record's node.
    Record(usize),
    /// One list for all the copies of a case that spreads make.
    Args(Arc<[usize]>),
}

struct Case {
    tag: Py<PyString>,
    payload: Payload,
}

enum Node {
    String,
    Bytes,
    Bool,
    Decimal,
    Any,
    /// `Int`, or a sized integer with its range.
    Int(Option<(i128, i128)>),
    /// `Float32` (`single`) or `Float64`, and the pure code's NaN and infinities (the same objects).
    Float {
        single: bool,
        nan: Py<PyAny>,
        inf: Py<PyAny>,
        neg_inf: Py<PyAny>,
    },
    /// A std/time type: its tag, and its rule's `run`.
    Time {
        name: Box<str>,
        tag: Py<PyString>,
        check: Py<PyAny>,
    },
    Array(usize),
    Map(usize),
    Maybe(usize),
    Secret(usize),
    Record(Rec),
    Variant {
        open: bool,
        cases: Vec<Case>,
        tags: Names,
    },
    /// A type's rule (its `run`) on its node.
    Checked {
        inner: usize,
        check: Py<PyAny>,
    },
    /// `std/uuid#Uuid` as stdlib `uuid.UUID`.
    Uuid(usize),
}

/// The native plan of one type: its nodes, the type's own first.
#[pyclass(frozen, module = "haus._native", name = "SchemaPlan")]
pub(crate) struct Plan {
    nodes: Vec<Node>,
}

fn index(x: &Bound<'_, PyAny>, n: usize) -> PyResult<usize> {
    let i: usize = x.extract()?;
    if i >= n {
        return Err(PyTypeError::new_err(
            "haus._native: a plan's index out of range",
        ));
    }
    Ok(i)
}

/// The plan of `nodes` (`_plan_nodes` in _decode.py), or None for one it doesn't decode.
pub(crate) fn plan(nodes: &Bound<'_, PyList>) -> PyResult<Option<Plan>> {
    let n = nodes.len();
    if n == 0 {
        return Ok(None);
    }
    let mut out = Vec::with_capacity(n);
    // Copies of a case share one tuple of arguments, which `nodes` keeps: read once (spec §14, "The work of loading").
    let mut lists: HashMap<*mut ffi::PyObject, Arc<[usize]>> = HashMap::new();
    let mut reader = Reader {
        state: RandomState::new(),
        known: HashMap::new(),
    };
    for item in nodes.iter() {
        let t = item.cast::<PyTuple>()?;
        let kind: String = t.get_item(0)?.extract()?;
        let node = match kind.as_str() {
            "string" => Node::String,
            "bytes" => Node::Bytes,
            "bool" => Node::Bool,
            "decimal" => Node::Decimal,
            "any" => Node::Any,
            "int" => {
                let low: Option<i128> = t.get_item(1)?.extract()?;
                let high: Option<i128> = t.get_item(2)?.extract()?;
                match (low, high) {
                    (Some(l), Some(h)) => Node::Int(Some((l, h))),
                    _ => Node::Int(None),
                }
            }
            "float32" | "float64" => Node::Float {
                single: kind == "float32",
                nan: t.get_item(1)?.unbind(),
                inf: t.get_item(2)?.unbind(),
                neg_inf: t.get_item(3)?.unbind(),
            },
            "time" => {
                let tag = t.get_item(1)?.cast_into::<PyString>()?;
                Node::Time {
                    name: tag.to_str()?.into(),
                    tag: tag.unbind(),
                    check: t.get_item(2)?.unbind(),
                }
            }
            "array" => Node::Array(index(&t.get_item(1)?, n)?),
            "map" => Node::Map(index(&t.get_item(1)?, n)?),
            "maybe" => Node::Maybe(index(&t.get_item(1)?, n)?),
            "secret" => Node::Secret(index(&t.get_item(1)?, n)?),
            "checked" => Node::Checked {
                inner: index(&t.get_item(1)?, n)?,
                check: t.get_item(2)?.unbind(),
            },
            "uuid" => Node::Uuid(index(&t.get_item(1)?, n)?),
            "record" => {
                let closed: bool = t.get_item(1)?.extract()?;
                let mut fields: Vec<Field> = Vec::new();
                let mut keys = Vec::new();
                for f in t.get_item(2)?.cast::<PyTuple>()?.iter() {
                    let f = f.cast::<PyTuple>()?;
                    let key = f.get_item(0)?.cast_into::<PyString>()?;
                    keys.push(reader.name(&key)?);
                    fields.push(Field {
                        key: key.unbind(),
                        node: index(&f.get_item(1)?, n)?,
                        optional: f.get_item(2)?.extract()?,
                    });
                }
                let required = fields.iter().filter(|f| !f.optional).count();
                Node::Record(Rec {
                    closed,
                    fields,
                    required,
                    names: reader.names(keys),
                })
            }
            "variant" => {
                let open: bool = t.get_item(1)?.extract()?;
                let mut cases = Vec::new();
                let mut tags = Vec::new();
                for c in t.get_item(2)?.cast::<PyTuple>()?.iter() {
                    let c = c.cast::<PyTuple>()?;
                    let tag = c.get_item(0)?.cast_into::<PyString>()?;
                    tags.push(reader.name(&tag)?);
                    let kind: u8 = c.get_item(1)?.extract()?;
                    let payload = match kind {
                        0 => Payload::Unit,
                        1 => Payload::Record(index(&c.get_item(2)?, n)?),
                        _ => {
                            let args = c.get_item(2)?;
                            Payload::Args(match lists.get(&args.as_ptr()) {
                                Some(list) => Arc::clone(list),
                                None => {
                                    let list = args
                                        .cast::<PyTuple>()?
                                        .iter()
                                        .map(|i| index(&i, n))
                                        .collect::<PyResult<Arc<[usize]>>>()?;
                                    lists.insert(args.as_ptr(), Arc::clone(&list));
                                    list
                                }
                            })
                        }
                    };
                    cases.push(Case {
                        tag: tag.unbind(),
                        payload,
                    });
                }
                Node::Variant {
                    open,
                    cases,
                    tags: reader.names(tags),
                }
            }
            _ => return Ok(None),
        };
        out.push(node);
    }
    // A record case is a record's node.
    for node in &out {
        if let Node::Variant { cases, .. } = node {
            for c in cases {
                if let Payload::Record(r) = c.payload
                    && !matches!(out[r], Node::Record(_))
                {
                    return Ok(None);
                }
            }
        }
    }
    // Secret and Checked decode their node at the same value: a cycle of them would never end (the
    // schema checker refuses one; this doesn't rely on it).
    let same_value = |node: &Node| match node {
        Node::Secret(i) | Node::Checked { inner: i, .. } | Node::Uuid(i) => Some(*i),
        _ => None,
    };
    for start in 0..out.len() {
        let (mut at, mut hops) = (start, 0);
        while let Some(next) = same_value(&out[at]) {
            hops += 1;
            if hops > out.len() {
                return Ok(None);
            }
            at = next;
        }
    }
    Ok(Some(Plan { nodes: out }))
}

// ── values read ──────────────────────────────────────────────

/// A value to decode: one the Rust parser read, or one of the package's value objects (borrowed).
#[derive(Clone, Copy)]
pub(crate) enum Val<'v> {
    R(&'v Value),
    P(Obj),
}

#[derive(Clone, Copy)]
enum Items<'v> {
    R(&'v [Value]),
    /// A tuple.
    P(Obj),
}

impl<'v> Items<'v> {
    #[inline]
    fn len(self) -> usize {
        match self {
            Items::R(s) => s.len(),
            Items::P(t) => unsafe { tuple_len(t) },
        }
    }

    #[inline]
    fn get(self, i: usize) -> Val<'v> {
        match self {
            Items::R(s) => Val::R(&s[i]),
            Items::P(t) => Val::P(unsafe { tuple_item(t, i) }),
        }
    }
}

#[derive(Clone, Copy)]
enum Fields<'v> {
    R(&'v [(String, Value)]),
    /// A dict.
    P(Obj),
}

/// A record key: the parser's text, or the `str` of a value object.
#[derive(Clone, Copy)]
enum Key<'v> {
    R(&'v str),
    P(Obj),
}

impl<'v> Fields<'v> {
    fn len(self) -> usize {
        match self {
            Fields::R(s) => s.len(),
            Fields::P(d) => unsafe { dict_len(d) },
        }
    }

    /// Room for a reference to each value object ([`Val::keep`]).
    fn room(self) -> Vec<Owned> {
        match self {
            Fields::R(_) => Vec::new(),
            Fields::P(_) => Vec::with_capacity(self.len()),
        }
    }

    /// `f` on each field in order: its key's text, the key, and the value, borrowed from the dict: an `f` that runs
    /// Python code, which could change the dict, keeps them itself.
    fn each(self, mut f: impl FnMut(&'v str, Key<'v>, Val<'v>) -> Res<()>) -> Res<()> {
        match self {
            Fields::R(s) => {
                for (k, v) in s {
                    f(k, Key::R(k), Val::R(v))?;
                }
                Ok(())
            }
            Fields::P(d) => unsafe {
                let mut pos: ffi::Py_ssize_t = 0;
                let mut k: Obj = ptr::null_mut();
                let mut v: Obj = ptr::null_mut();
                while ffi::PyDict_Next(d, &mut pos, &mut k, &mut v) != 0 {
                    let Some(text) = crate::model::utf8(k) else {
                        return Err(Stop::Back);
                    };
                    f(text, Key::P(k), Val::P(v))?;
                }
                Ok(())
            },
        }
    }
}

/// What a value is, its parts borrowed.
enum Shape<'v> {
    Number(&'v str),
    String(&'v str),
    Bytes(&'v [u8]),
    Array(Items<'v>),
    Record(Fields<'v>),
    Variant(&'v str, Items<'v>),
}

impl<'v> Val<'v> {
    /// A strong reference to a value object, for a field of a record that is decoded once all are found: a rule
    /// runs Python code, which could meanwhile take it out of the dict.
    fn keep(self) -> Option<Owned> {
        match self {
            Val::R(_) => None,
            Val::P(o) => Some(borrowed(o)),
        }
    }

    /// None for an object that isn't a value as the constructors build them (the pure code then decides).
    #[inline]
    fn shape(self, m: &Model) -> Option<Shape<'v>> {
        match self {
            Val::R(v) => Some(match v {
                Value::Number(n) => Shape::Number(n.as_str()),
                Value::String(s) => Shape::String(s.as_str()),
                Value::Bytes(b) => Shape::Bytes(b.as_slice()),
                Value::Array(items) => Shape::Array(Items::R(items.as_slice())),
                Value::Record(r) => Shape::Record(Fields::R(r.as_slice())),
                Value::Variant { tag, args } => {
                    Shape::Variant(tag.as_str(), Items::R(args.as_slice()))
                }
            }),
            Val::P(o) => unsafe {
                m.view(o).map(|v| match v {
                    View::Number(t) => Shape::Number(t),
                    View::String(s) => Shape::String(s),
                    View::Bytes(b) => Shape::Bytes(b),
                    View::Array(t) => Shape::Array(Items::P(t)),
                    View::Record(d) => Shape::Record(Fields::P(d)),
                    View::Variant(tag, t) => Shape::Variant(tag, Items::P(t)),
                })
            },
        }
    }
}

impl Shape<'_> {
    /// The characters of a value's own, without those of its parts: of its text, its tag or its keys, and the hex
    /// digits of bytes.
    fn characters(&self) -> Res<u64> {
        Ok(match *self {
            Shape::Number(s) | Shape::String(s) | Shape::Variant(s, _) => chars(s) as u64,
            Shape::Bytes(b) => 2 * b.len() as u64,
            Shape::Array(_) => 0,
            Shape::Record(fields) => {
                let mut n = 0;
                fields.each(|k, _, _| {
                    n += chars(k) as u64;
                    Ok(())
                })?;
                n
            }
        })
    }

    /// How many parts it has.
    fn parts(&self) -> usize {
        match *self {
            Shape::Array(items) | Shape::Variant(_, items) => items.len(),
            Shape::Record(fields) => fields.len(),
            _ => 0,
        }
    }

    /// A strong reference to a value object's tuple or dict while its parts are decoded: a rule runs
    /// Python code, and another thread could meanwhile set the value's slot to another object.
    fn keep(&self) -> Option<Owned> {
        match *self {
            Shape::Array(Items::P(o))
            | Shape::Variant(_, Items::P(o))
            | Shape::Record(Fields::P(o)) => Some(borrowed(o)),
            _ => None,
        }
    }
}

// ── decoding ─────────────────────────────────────────────────

/// Why decoding stopped: the pure code decides (any error), or an exception to raise as it is.
pub(crate) enum Stop {
    Back,
    Raise(PyErr),
}

type Res<T> = Result<T, Stop>;

/// The Python error set: raised if it isn't an `Exception` (`KeyboardInterrupt`), else cleared.
fn fetched(py: Python<'_>) -> Stop {
    match PyErr::take(py) {
        Some(e) if !e.is_instance_of::<PyException>(py) => Stop::Raise(e),
        _ => Stop::Back,
    }
}

#[inline]
fn owned(py: Python<'_>, p: Obj) -> Res<Owned> {
    if p.is_null() {
        Err(fetched(py))
    } else {
        Ok(Owned(p))
    }
}

#[inline]
fn borrowed(p: Obj) -> Owned {
    unsafe { ffi::Py_INCREF(p) };
    Owned(p)
}

/// A part of a value object (borrowed, which `view` found set), as a new reference.
#[inline]
fn part(p: Obj) -> Res<Owned> {
    if p.is_null() {
        Err(Stop::Back)
    } else {
        Ok(borrowed(p))
    }
}

/// Frames of `Cx::decode` at most: four per level of the deepest nesting the native core reads
/// (256), with room to spare. Deeper (a long chain of secrets and rules) is the pure code's.
const MAX_FRAMES: u32 = 1100;

struct Cx<'py, 'p, 'v> {
    py: Python<'py>,
    m: &'static Model,
    h: &'static Host,
    nodes: &'p [Node],
    /// The value decoded, and its count, made when the steps allowed once are used up.
    root: Val<'v>,
    input: Option<Input<'v>>,
    steps: u64,
    max_steps: u64,
    max_depth: u64,
    /// The length of the text the value was read from.
    text_length: usize,
    frames: u32,
    /// Builds the values of an `Any` and of unknown cases, from parsed values.
    builder: Option<Builder<'py, 'v>>,
}

impl<'py, 'p, 'v> Cx<'py, 'p, 'v> {
    /// `n` more steps. More of the input is counted when those allowed so far are used up, as `_At.over_budget` does.
    #[inline]
    fn took(&mut self, n: u64) -> Res<()> {
        self.steps += n;
        if self.steps <= self.max_steps {
            Ok(())
        } else {
            self.over_budget()
        }
    }

    #[cold]
    fn over_budget(&mut self) -> Res<()> {
        let input = match self.input.take() {
            Some(input) => input,
            None => Input::new(self.m, self.root)?,
        };
        let input = self.input.insert(input);
        while self.steps > self.max_steps {
            self.max_steps = self.max_steps.saturating_add(input.next(self.m)?);
        }
        Ok(())
    }

    /// The depth of a child, as `_At.child`.
    #[inline]
    fn child(&self, depth: u64) -> Res<u64> {
        if depth >= self.max_depth {
            Err(Stop::Back)
        } else {
            Ok(depth + 1)
        }
    }

    /// The depth of a payload's only argument, as `_At.argument`: a record there is the payload's own level.
    #[inline]
    fn argument(&self, v: Val<'v>, depth: u64) -> Res<u64> {
        let inside = self.child(depth)?;
        Ok(if matches!(v.shape(self.m), Some(Shape::Record(_))) {
            depth
        } else {
            inside
        })
    }

    fn decode(&mut self, n: usize, v: Val<'v>, depth: u64) -> Res<Owned> {
        if self.frames >= MAX_FRAMES {
            return Err(Stop::Back);
        }
        self.frames += 1;
        let r = self.node(n, v, depth);
        self.frames -= 1;
        r
    }

    fn node(&mut self, n: usize, v: Val<'v>, depth: u64) -> Res<Owned> {
        let nodes = self.nodes;
        let node = &nodes[n];
        match node {
            Node::Checked { inner, check } => {
                let x = self.decode(*inner, v, depth)?;
                self.check(check, x.0)?;
                return Ok(x);
            }
            Node::Uuid(inner) => {
                let x = self.decode(*inner, v, depth)?;
                let payload = unsafe { self.m.slot(x.0, self.h.tagged_payload) };
                if payload.is_null()
                    || unsafe { ffi::PyTuple_CheckExact(payload) } == 0
                    || unsafe { tuple_len(payload) } != 1
                {
                    return Err(Stop::Back);
                }
                let s = unsafe { Bound::from_borrowed_ptr(self.py, tuple_item(payload, 0)) };
                let u = self
                    .h
                    .uuid_cls
                    .bind(self.py)
                    .call1((s,))
                    .map_err(|e| stop(self.py, e))?;
                return Ok(Owned(u.into_ptr()));
            }
            Node::Secret(item) => {
                self.took(1)?;
                let x = self.decode(*item, v, depth)?;
                let h = self.h;
                return self.make(&h.secret, &[(h.secret_value, x.0)]);
            }
            _ => {}
        }
        let Some(shape) = v.shape(self.m) else {
            return Err(Stop::Back);
        };
        self.took(match node {
            // What is inside an `Any` takes no work.
            Node::Any => 1,
            // Keys are counted as they are read.
            Node::Record(_) | Node::Map(_) => 1,
            _ => 1 + shape.characters()?,
        })?;
        let _kept = shape.keep();
        let py = self.py;
        unsafe {
            match (node, shape) {
                (Node::String, Shape::String(s)) => self.text(v, s, self.m.string_value),
                (Node::Decimal, Shape::Number(t)) => self.text(v, t, self.m.number_text),
                (Node::Bytes, Shape::Bytes(b)) => match v {
                    Val::R(_) => owned(
                        py,
                        ffi::PyBytes_FromStringAndSize(
                            b.as_ptr().cast(),
                            b.len() as ffi::Py_ssize_t,
                        ),
                    ),
                    Val::P(o) => part(self.m.slot(o, self.m.bytes_data)),
                },
                (Node::Bool, Shape::Variant(tag, items)) if items.len() == 0 => match tag {
                    "True" => Ok(borrowed(ffi::Py_True())),
                    "False" => Ok(borrowed(ffi::Py_False())),
                    _ => Err(Stop::Back),
                },
                (Node::Any, _) => self.raw(v),
                (Node::Int(range), Shape::Number(t)) => int(py, t, *range),
                (Node::Float { single, .. }, Shape::Number(t)) => float(py, t, *single),
                (
                    Node::Float {
                        nan, inf, neg_inf, ..
                    },
                    Shape::Variant(tag, items),
                ) if items.len() == 0 => match tag {
                    "NaN" => Ok(borrowed(nan.as_ptr())),
                    "Infinity" => Ok(borrowed(inf.as_ptr())),
                    "NegInfinity" => Ok(borrowed(neg_inf.as_ptr())),
                    _ => Err(Stop::Back),
                },
                (Node::Time { name, tag, check }, Shape::Variant(t, items))
                    if t == &**name && items.len() == 1 =>
                {
                    let arg = items.get(0);
                    let Some(Shape::String(s)) = arg.shape(self.m) else {
                        return Err(Stop::Back);
                    };
                    self.took(1 + chars(s) as u64)?;
                    let text = self.text(arg, s, self.m.string_value)?;
                    // The rule sees `Tagged(name, (text,))`, as `_StdTime` hands it.
                    let args = owned(py, ffi::PyTuple_New(1))?;
                    ffi::PyTuple_SetItem(args.0, 0, borrowed(text.0).take());
                    let h = self.h;
                    let tagged = self.make(
                        &h.tagged,
                        &[(h.tagged_tag, tag.as_ptr()), (h.tagged_payload, args.0)],
                    )?;
                    self.check(check, tagged.0)?;
                    Ok(text)
                }
                (Node::Array(item), Shape::Array(items)) => {
                    let len = items.len();
                    let d = if len > 0 { self.child(depth)? } else { depth };
                    let t = empty_tuple(py, len).map_err(|e| stop(py, e))?;
                    for i in 0..len {
                        let y = self.decode(*item, items.get(i), d)?;
                        ffi::PyTuple_SetItem(t.0, i as ffi::Py_ssize_t, y.take());
                    }
                    Ok(filled(t))
                }
                (Node::Map(value), Shape::Record(fields)) => {
                    let dict = owned(py, ffi::PyDict_New())?;
                    let mut d = None;
                    fields.each(|text, key, x| {
                        self.took(chars(text) as u64)?;
                        let dd = match d {
                            Some(dd) => dd,
                            None => *d.insert(self.child(depth)?),
                        };
                        let k = self.key(key)?;
                        let _kept = x.keep();
                        let y = self.decode(*value, x, dd)?;
                        if ffi::PyDict_SetItem(dict.0, k.0, y.0) != 0 {
                            return Err(fetched(py));
                        }
                        Ok(())
                    })?;
                    Ok(dict)
                }
                (Node::Maybe(item), Shape::Variant(tag, items)) => match (tag, items.len()) {
                    ("None", 0) => self.make(&self.h.nothing, &[]),
                    ("Some", 1) => {
                        let d = self.argument(items.get(0), depth)?;
                        let x = self.decode(*item, items.get(0), d)?;
                        let h = self.h;
                        self.make(&h.some, &[(h.some_value, x.0)])
                    }
                    _ => Err(Stop::Back),
                },
                (Node::Record(rec), Shape::Record(fields)) => self.fields(rec, fields, depth),
                (Node::Variant { open, cases, tags }, Shape::Variant(tag, items)) => {
                    let h = self.h;
                    let Some(c) = tags.find(tag) else {
                        if !open {
                            return Err(Stop::Back);
                        }
                        let raw = self.raw(v)?;
                        return self.make(&h.unknown, &[(h.unknown_value, raw.0)]);
                    };
                    let case = &cases[c];
                    let payload = match &case.payload {
                        Payload::Unit if items.len() == 0 => owned(py, ffi::PyTuple_New(0))?,
                        Payload::Record(r) if items.len() == 1 => {
                            let Node::Record(rec) = &nodes[*r] else {
                                return Err(Stop::Back);
                            };
                            let Some(record @ Shape::Record(fields)) = items.get(0).shape(self.m)
                            else {
                                return Err(Stop::Back);
                            };
                            self.took(1)?;
                            let _kept = record.keep();
                            self.fields(rec, fields, depth)?
                        }
                        Payload::Args(args) if items.len() == args.len() => {
                            let d = match args.len() {
                                0 => depth,
                                1 => self.argument(items.get(0), depth)?,
                                _ => self.child(depth)?,
                            };
                            let t = empty_tuple(py, args.len()).map_err(|e| stop(py, e))?;
                            for (i, a) in args.iter().enumerate() {
                                let y = self.decode(*a, items.get(i), d)?;
                                ffi::PyTuple_SetItem(t.0, i as ffi::Py_ssize_t, y.take());
                            }
                            filled(t)
                        }
                        _ => return Err(Stop::Back),
                    };
                    self.make(
                        &h.tagged,
                        &[
                            (h.tagged_tag, case.tag.as_ptr()),
                            (h.tagged_payload, payload.0),
                        ],
                    )
                }
                _ => Err(Stop::Back),
            }
        }
    }

    /// The listed fields of a record as a dict, in the schema's order (`_Record.read_fields`). Where the type lists
    /// many more than there are, only those there are looked at, as `_Record.looked_at` does.
    fn fields(&mut self, rec: &'p Rec, fields: Fields<'v>, depth: u64) -> Res<Owned> {
        let n = rec.fields.len();
        if n > 2 * fields.len() + 16 {
            return self.few_fields(rec, fields, depth);
        }
        let mut small: [Option<Val<'v>>; 16] = [None; 16];
        let mut large: Vec<Option<Val<'v>>> = Vec::new();
        let slots: &mut [Option<Val<'v>>] = if n <= small.len() {
            &mut small[..n]
        } else {
            large.resize(n, None);
            &mut large
        };
        let mut held = fields.room();
        let mut any = false;
        let mut characters = 0;
        fields.each(|k, _, x| {
            characters += chars(k) as u64;
            match rec.names.find(k) {
                Some(i) => {
                    held.extend(x.keep());
                    slots[i] = Some(x);
                    any = true;
                }
                None if rec.closed => return Err(Stop::Back),
                None => {}
            }
            Ok(())
        })?;
        self.took(characters)?;
        let d = if any { self.child(depth)? } else { depth };
        let dict = owned(self.py, unsafe { ffi::PyDict_New() })?;
        for (f, x) in rec.fields.iter().zip(slots.iter()) {
            match x {
                Some(x) => self.field(&dict, f, *x, d)?,
                None if !f.optional => return Err(Stop::Back),
                None => {}
            }
        }
        Ok(dict)
    }

    /// [`Cx::fields`], for a record with few of the fields its type lists.
    fn few_fields(&mut self, rec: &'p Rec, fields: Fields<'v>, depth: u64) -> Res<Owned> {
        let mut held = fields.room();
        let mut found: Vec<(usize, Val<'v>)> = Vec::with_capacity(fields.len());
        let mut characters = 0;
        fields.each(|k, _, x| {
            characters += chars(k) as u64;
            match rec.names.find(k) {
                Some(i) => {
                    held.extend(x.keep());
                    found.push((i, x));
                    Ok(())
                }
                None if rec.closed => Err(Stop::Back),
                None => Ok(()),
            }
        })?;
        self.took(characters)?;
        if found
            .iter()
            .filter(|(i, _)| !rec.fields[*i].optional)
            .count()
            != rec.required
        {
            return Err(Stop::Back);
        }
        found.sort_unstable_by_key(|(i, _)| *i);
        let d = if found.is_empty() {
            depth
        } else {
            self.child(depth)?
        };
        let dict = owned(self.py, unsafe { ffi::PyDict_New() })?;
        for (i, x) in found {
            self.field(&dict, &rec.fields[i], x, d)?;
        }
        Ok(dict)
    }

    fn field(&mut self, dict: &Owned, f: &'p Field, x: Val<'v>, depth: u64) -> Res<()> {
        let y = self.decode(f.node, x, depth)?;
        match unsafe { ffi::PyDict_SetItem(dict.0, f.key.as_ptr(), y.0) } {
            0 => Ok(()),
            _ => Err(fetched(self.py)),
        }
    }

    /// The text of a string or number: a new `str`, or the value object's own.
    fn text(&self, v: Val<'v>, s: &str, slot: Obj) -> Res<Owned> {
        unsafe {
            match v {
                Val::R(_) => owned(
                    self.py,
                    ffi::PyUnicode_FromStringAndSize(s.as_ptr().cast(), s.len() as ffi::Py_ssize_t),
                ),
                Val::P(o) => part(self.m.slot(o, slot)),
            }
        }
    }

    /// The value itself, as a value object (`Any`, `Unknown`).
    fn raw(&mut self, v: Val<'v>) -> Res<Owned> {
        match v {
            Val::R(v) => self.builder()?.one(v).map_err(|e| stop(self.py, e)),
            Val::P(o) => Ok(borrowed(o)),
        }
    }

    fn key(&mut self, k: Key<'v>) -> Res<Owned> {
        match k {
            Key::R(s) => self.builder()?.key(s).map_err(|e| stop(self.py, e)),
            Key::P(o) => Ok(borrowed(o)),
        }
    }

    fn builder(&mut self) -> Res<&mut Builder<'py, 'v>> {
        let builder = match self.builder.take() {
            Some(builder) => builder,
            None => Builder::new(self.py, self.m, self.max_depth as usize, self.text_length)
                .map_err(|e| stop(self.py, e))?,
        };
        Ok(self.builder.insert(builder))
    }

    /// An instance of a host class with its slots set (borrowed values): as its constructor makes it.
    fn make(&self, c: &Class, slots: &[(Obj, Obj)]) -> Res<Owned> {
        unsafe {
            let o = owned(self.py, self.m.alloc(c))?;
            for &(d, v) in slots {
                if self.m.set(o.0, d, v) != 0 {
                    return Err(fetched(self.py));
                }
            }
            Ok(o)
        }
    }

    /// A rule's `run(x)`: the steps it took if it accepts, an `int`, else its message.
    fn check(&mut self, run: &Py<PyAny>, x: Obj) -> Res<()> {
        let x = unsafe { Bound::from_borrowed_ptr(self.py, x) };
        match run.bind(self.py).call1((x,)) {
            Ok(r) => match r.extract::<u64>() {
                Ok(steps) => self.took(steps),
                Err(_) => Err(Stop::Back),
            },
            Err(e) => Err(stop(self.py, e)),
        }
    }
}

fn stop(py: Python<'_>, e: PyErr) -> Stop {
    if e.is_instance_of::<PyException>(py) {
        Stop::Back
    } else {
        Stop::Raise(e)
    }
}

/// An integer (`_Int`): a normalized literal without fraction or exponent, in the range of a sized one.
fn int(py: Python<'_>, t: &str, range: Option<(i128, i128)>) -> Res<Owned> {
    let b = t.as_bytes();
    let digits = b.strip_prefix(b"-").unwrap_or(b);
    if digits.is_empty() || !digits.iter().all(u8::is_ascii_digit) {
        return Err(Stop::Back);
    }
    unsafe {
        match range {
            Some((low, high)) => {
                // A literal longer than the bounds' can't be in range.
                if t.len() > 21 {
                    return Err(Stop::Back);
                }
                let n: i128 = t.parse().map_err(|_| Stop::Back)?;
                if n < low || n > high {
                    return Err(Stop::Back);
                }
                if let Ok(x) = i64::try_from(n) {
                    owned(py, ffi::PyLong_FromLongLong(x))
                } else if let Ok(x) = u64::try_from(n) {
                    owned(py, ffi::PyLong_FromUnsignedLongLong(x))
                } else {
                    Err(Stop::Back)
                }
            }
            None if t.len() <= 18 => owned(
                py,
                ffi::PyLong_FromLongLong(t.parse().map_err(|_| Stop::Back)?),
            ),
            // `int(text)`, as `to_int` below 4000 digits (with CPython's limit on digits, if lowered).
            None if t.len() < 4000 => {
                let mut c = Vec::with_capacity(t.len() + 1);
                c.extend_from_slice(b);
                c.push(0);
                owned(
                    py,
                    ffi::PyLong_FromString(c.as_ptr().cast(), ptr::null_mut(), 10),
                )
            }
            None => Err(Stop::Back),
        }
    }
}

/// Whether `t` is a normalized decimal literal, `-?[0-9]+(\.[0-9]+)?(e-?[0-9]+)?` (`_LITERAL` in _float.py).
fn literal(t: &str) -> bool {
    fn digits(b: &[u8]) -> usize {
        b.iter().take_while(|c| c.is_ascii_digit()).count()
    }
    let b = t.as_bytes();
    let mut i = usize::from(b.first() == Some(&b'-'));
    let n = digits(&b[i..]);
    if n == 0 {
        return false;
    }
    i += n;
    if b.get(i) == Some(&b'.') {
        let n = digits(&b[i + 1..]);
        if n == 0 {
            return false;
        }
        i += 1 + n;
    }
    if b.get(i) == Some(&b'e') {
        i += 1;
        if b.get(i) == Some(&b'-') {
            i += 1;
        }
        let n = digits(&b[i..]);
        if n == 0 {
            return false;
        }
        i += n;
    }
    i == b.len()
}

/// A float (`_Float`): the nearest binary64 or binary32 value, rounded once from the decimal (both
/// `str::parse` and the pure code round correctly, ties to even); too large is the pure code's error.
fn float(py: Python<'_>, t: &str, single: bool) -> Res<Owned> {
    if !literal(t) {
        return Err(Stop::Back);
    }
    let x = if single {
        t.parse::<f32>().map(f64::from)
    } else {
        t.parse::<f64>()
    };
    match x {
        Ok(x) if x.is_finite() => owned(py, unsafe { ffi::PyFloat_FromDouble(x) }),
        _ => Err(Stop::Back),
    }
}

/// Counts the input for the steps it allows, as far as they are needed: most decoding takes far fewer than its input
/// allows, and then only a small part of it is counted.
struct Input<'v> {
    /// The values not counted yet, kept while rules run Python code.
    uncounted: Vec<(Val<'v>, Option<Owned>)>,
    /// How many more parts there can be, as each takes a character at least when it is written: the count of a value
    /// that contains itself ends there.
    room: u64,
}

impl<'v> Input<'v> {
    fn new(m: &Model, root: Val<'v>) -> Res<Input<'v>> {
        let room = match root {
            Val::R(_) => u64::MAX,
            Val::P(o) => unsafe { m.shape(o) }.ok_or(Stop::Back)?.1,
        };
        let uncounted = vec![(root, root.keep())];
        Ok(Input { uncounted, room })
    }

    /// The steps that one more value allows, without its parts (`STEPS_PER_VALUE` and `STEPS_PER_CHARACTER` in
    /// _decode.py); none when all are counted.
    fn next(&mut self, m: &Model) -> Res<u64> {
        let Some((v, _kept)) = self.uncounted.pop() else {
            return Err(Stop::Back);
        };
        let shape = v.shape(m).ok_or(Stop::Back)?;
        let parts = shape.parts();
        self.room = self.room.checked_sub(parts as u64).ok_or(Stop::Back)?;
        self.uncounted.reserve(parts);
        match shape {
            Shape::Array(items) | Shape::Variant(_, items) => {
                for i in 0..items.len() {
                    let x = items.get(i);
                    self.uncounted.push((x, x.keep()));
                }
            }
            Shape::Record(fields) => fields.each(|_, _, x| {
                self.uncounted.push((x, x.keep()));
                Ok(())
            })?,
            Shape::Number(_) | Shape::String(_) | Shape::Bytes(_) => {}
        }
        Ok(shape.characters()?.saturating_mul(65).saturating_add(193))
    }
}

/// Decodes `root`, read from a text of `text_length` bytes if it is a parsed value, with `plan`, within
/// the depth limit and the budget of steps: the result, or None for the pure code to decode.
pub(crate) fn run<'py>(
    py: Python<'py>,
    m: &'static Model,
    plan: &Plan,
    root: Val<'_>,
    max_depth: usize,
    text_length: usize,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let mut cx = Cx {
        py,
        m,
        h: host(py)?,
        nodes: &plan.nodes,
        root,
        input: None,
        steps: 0,
        max_steps: 1024,
        max_depth: max_depth as u64,
        text_length,
        frames: 0,
        builder: None,
    };
    match cx.decode(0, root, 0) {
        Ok(x) => Ok(Some(unsafe { Bound::from_owned_ptr(py, x.take()) })),
        Err(Stop::Back) => Ok(None),
        Err(Stop::Raise(e)) => Err(e),
    }
}
