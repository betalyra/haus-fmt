//! Parsed values as the package's Value objects: built directly, each
//! container with the depth and size the pure code records (haus/_value.py,
//! `_items_shape` and `_payload_shape`).
//!
//! The garbage collector is told what can't be in a reference cycle, as
//! CPython does for its own containers (a dict of strings, a tuple of
//! numbers): a number, string or byte string holds only a `str` or `bytes`,
//! and a container whose parts are all such (or containers of them) can't
//! reach itself, since values are immutable. They are untracked, so that
//! collections don't walk parsed documents (the pure code's values are
//! tracked: the difference shows in `gc.is_tracked`, and nowhere else).

use crate::model::{Class, Model, Obj};
use haus::Value;
use pyo3::ffi;
use pyo3::prelude::*;
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex, MutexGuard};

/// A new reference, released when dropped unless taken.
pub(crate) struct Owned(pub(crate) Obj);

impl Owned {
    /// `p`, a new reference, or the Python error if it is null.
    #[inline]
    pub(crate) fn new(py: Python<'_>, p: Obj) -> PyResult<Owned> {
        if p.is_null() { Err(PyErr::fetch(py)) } else { Ok(Owned(p)) }
    }

    #[inline]
    pub(crate) fn take(self) -> Obj {
        let p = self.0;
        std::mem::forget(self);
        p
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { ffi::Py_DECREF(self.0) }
    }
}

/// Keys and tags kept from parse to parse, as `str`s (strong references):
/// at most `KEPT` of them, each at most `KEPT_LENGTH` bytes long; when full,
/// they start over. Field names and tags repeat across the documents of an
/// application, and a `str` made once is hashed once.
pub(crate) struct Names(HashMap<Box<str>, Obj>);

// Used only with the GIL held.
unsafe impl Send for Names {}

const KEPT: usize = 4096;
const KEPT_LENGTH: usize = 64;

static NAMES: LazyLock<Mutex<Names>> = LazyLock::new(|| Mutex::new(Names(HashMap::new())));

/// Builds the values of one parse. Keys and tags repeat from record to
/// record, and from document to document: each distinct one is made once,
/// as one `str`.
pub(crate) struct Builder<'py, 'v> {
    py: Python<'py>,
    m: &'static Model,
    /// The keys and tags of this parse that aren't kept for the next.
    names: HashMap<&'v str, Owned>,
    /// Those that are, unless another parse has them right now.
    kept: Option<MutexGuard<'static, Names>>,
}

/// A value with the depth and size it records (spec §7): 0 and 1 for a
/// scalar; and whether the garbage collector tracks it.
struct Built {
    obj: Owned,
    depth: u64,
    size: u64,
    tracked: bool,
}

impl<'py, 'v> Builder<'py, 'v> {
    pub(crate) fn new(py: Python<'py>, m: &'static Model) -> Self {
        // Never wait: another thread's parse may hold them while it runs Python code (a finalizer
        // during an allocation), and this one would wait with the GIL held.
        let kept = NAMES.try_lock().ok();
        Builder { py, m, names: HashMap::new(), kept }
    }

    /// The values of a file, as a list.
    pub(crate) fn list(&mut self, values: &'v [Value]) -> PyResult<Bound<'py, PyAny>> {
        unsafe {
            let list = Owned::new(self.py, ffi::PyList_New(values.len() as ffi::Py_ssize_t))?;
            for (i, v) in values.iter().enumerate() {
                let item = self.value(v)?.obj.take();
                // Steals the reference.
                ffi::PyList_SetItem(list.0, i as ffi::Py_ssize_t, item);
            }
            Ok(Bound::from_owned_ptr(self.py, list.take()))
        }
    }

    /// One value (with everything in it), as the parser's values are built.
    pub(crate) fn one(&mut self, v: &'v Value) -> PyResult<Owned> {
        self.value(v).map(|b| b.obj)
    }

    /// A record key as a `str`, made once per parse (or kept across parses).
    pub(crate) fn key(&mut self, s: &'v str) -> PyResult<Owned> {
        unsafe { self.name(s) }
    }

    fn value(&mut self, v: &'v Value) -> PyResult<Built> {
        unsafe {
            let m = self.m;
            match v {
                Value::Number(n) => self.scalar(&m.number, m.number_text, text(n.as_str())),
                Value::String(s) => self.scalar(&m.string, m.string_value, text(s.as_str())),
                Value::Bytes(b) => {
                    let b = b.as_slice();
                    let data = ffi::PyBytes_FromStringAndSize(b.as_ptr().cast(), b.len() as ffi::Py_ssize_t);
                    self.scalar(&m.bytes, m.bytes_data, data)
                }
                Value::Array(items) => {
                    let parts = self.tuple(items.as_slice())?;
                    self.container(&m.array, &[(m.array_items, parts.obj)], parts.depth, parts.size, parts.tracked)
                }
                Value::Record(r) => {
                    let parts = self.record(r.as_slice())?;
                    self.container(&m.record, &[(m.record_fields, parts.obj)], parts.depth, parts.size, parts.tracked)
                }
                Value::Variant { tag, args } => {
                    let tag = self.name(tag.as_str())?;
                    let parts = match args.as_slice() {
                        [] => {
                            Built { obj: Owned::new(self.py, ffi::PyTuple_New(0))?, depth: 0, size: 1, tracked: false }
                        }
                        [record @ Value::Record(_)] => {
                            // `Tag { … }`: the record's level, and one more value.
                            let record = self.value(record)?;
                            let t = Owned::new(self.py, ffi::PyTuple_New(1))?;
                            let tracked = record.tracked;
                            ffi::PyTuple_SetItem(t.0, 0, record.obj.take());
                            untrack(&t, tracked);
                            Built { obj: t, depth: record.depth, size: 1 + record.size, tracked }
                        }
                        items => self.tuple(items)?,
                    };
                    let slots = [(m.variant_tag, tag), (m.variant_args, parts.obj)];
                    self.container(&m.variant, &slots, parts.depth, parts.size, parts.tracked)
                }
            }
        }
    }

    /// A number, string or byte string with its one slot `d` set to `data` (a new reference, or null on error).
    unsafe fn scalar(&self, c: &Class, d: Obj, data: Obj) -> PyResult<Built> {
        unsafe {
            let data = Owned::new(self.py, data)?;
            let obj = Owned::new(self.py, self.m.alloc(c))?;
            if self.m.set(obj.0, d, data.0) != 0 {
                return Err(PyErr::fetch(self.py));
            }
            untrack(&obj, false);
            Ok(Built { obj, depth: 0, size: 1, tracked: false })
        }
    }

    /// A container of class `c` with its slots set to `slots`, and its depth and size.
    /// `tracked`: whether any of its parts is tracked.
    unsafe fn container(
        &self,
        c: &Class,
        slots: &[(Obj, Owned)],
        depth: u64,
        size: u64,
        tracked: bool,
    ) -> PyResult<Built> {
        unsafe {
            let m = self.m;
            let (depth_slot, size_slot) = match c.ty {
                t if t == m.array.ty => (m.array_depth, m.array_size),
                t if t == m.record.ty => (m.record_depth, m.record_size),
                _ => (m.variant_depth, m.variant_size),
            };
            let obj = Owned::new(self.py, m.alloc(c))?;
            let d = Owned::new(self.py, ffi::PyLong_FromUnsignedLongLong(depth))?;
            let s = Owned::new(self.py, ffi::PyLong_FromUnsignedLongLong(size))?;
            for (slot, v) in slots.iter().map(|(slot, v)| (*slot, v.0)).chain([(depth_slot, d.0), (size_slot, s.0)]) {
                if m.set(obj.0, slot, v) != 0 {
                    return Err(PyErr::fetch(self.py));
                }
            }
            untrack(&obj, tracked);
            Ok(Built { obj, depth, size, tracked })
        }
    }

    /// The items of an array or the arguments of a payload, as a tuple, with the depth and size of
    /// their container: one level more than the deepest, one value more than all of them.
    unsafe fn tuple(&mut self, items: &'v [Value]) -> PyResult<Built> {
        unsafe {
            let t = Owned::new(self.py, ffi::PyTuple_New(items.len() as ffi::Py_ssize_t))?;
            let (mut deepest, mut size, mut tracked) = (0, 1, false);
            for (i, x) in items.iter().enumerate() {
                let b = self.value(x)?;
                deepest = deepest.max(b.depth);
                size += b.size;
                tracked |= b.tracked;
                ffi::PyTuple_SetItem(t.0, i as ffi::Py_ssize_t, b.obj.take());
            }
            untrack(&t, tracked);
            Ok(Built { obj: t, depth: deepest + 1, size, tracked })
        }
    }

    /// The fields of a record as a `MappingProxyType` over a dict, with the record's depth and size.
    unsafe fn record(&mut self, fields: &'v [(String, Value)]) -> PyResult<Built> {
        unsafe {
            let d = Owned::new(self.py, ffi::PyDict_New())?;
            let (mut deepest, mut size, mut tracked) = (0, 1, false);
            for (k, x) in fields {
                let key = self.name(k)?;
                let b = self.value(x)?;
                deepest = deepest.max(b.depth);
                size += b.size;
                tracked |= b.tracked;
                if ffi::PyDict_SetItem(d.0, key.0, b.obj.0) != 0 {
                    return Err(PyErr::fetch(self.py));
                }
            }
            // A dict of untracked values is untracked already (CPython's own rule). The view over it stays
            // tracked: its deallocator expects it to be. What holds it needn't be.
            untrack(&d, tracked);
            let proxy = Owned::new(self.py, ffi::PyDictProxy_New(d.0))?;
            Ok(Built { obj: proxy, depth: deepest + 1, size, tracked })
        }
    }

    /// A key or tag as a `str`, made once: a new reference.
    unsafe fn name(&mut self, s: &'v str) -> PyResult<Owned> {
        unsafe {
            if s.len() <= KEPT_LENGTH
                && let Some(kept) = self.kept.as_deref_mut()
            {
                if let Some(&o) = kept.0.get(s) {
                    ffi::Py_INCREF(o);
                    return Ok(Owned(o));
                }
                let o = Owned::new(self.py, text(s))?;
                if kept.0.len() >= KEPT {
                    for (_, old) in kept.0.drain() {
                        ffi::Py_DECREF(old);
                    }
                }
                ffi::Py_INCREF(o.0);
                kept.0.insert(s.into(), o.0);
                return Ok(o);
            }
            if let Some(o) = self.names.get(s) {
                ffi::Py_INCREF(o.0);
                return Ok(Owned(o.0));
            }
            let o = Owned::new(self.py, text(s))?;
            ffi::Py_INCREF(o.0);
            self.names.insert(s, Owned(o.0));
            Ok(o)
        }
    }
}

/// Stops the garbage collector tracking `o` unless one of its parts is tracked.
#[inline]
unsafe fn untrack(o: &Owned, tracked: bool) {
    unsafe {
        if !tracked && ffi::PyObject_GC_IsTracked(o.0) != 0 {
            ffi::PyObject_GC_UnTrack(o.0.cast());
        }
    }
}

/// A new `str` (null on error).
#[inline]
unsafe fn text(s: &str) -> Obj {
    unsafe { ffi::PyUnicode_FromStringAndSize(s.as_ptr().cast(), s.len() as ffi::Py_ssize_t) }
}
