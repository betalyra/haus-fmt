//! Parsed values as the package's Value objects: built directly, each
//! container with the bounds of its depth and length that the pure code
//! records for all of a text (haus/_value.py, `parsed_shape`).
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
        if p.is_null() {
            Err(PyErr::fetch(py))
        } else {
            Ok(Owned(p))
        }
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
    /// The shape that every container records: `(~max_depth, 8 * (text_length + 1))`.
    shape: Owned,
    /// The keys and tags of this parse that aren't kept for the next.
    names: HashMap<&'v str, Owned>,
    /// Those that are, unless another parse has them right now.
    kept: Option<MutexGuard<'static, Names>>,
}

/// A value, and whether the garbage collector tracks it.
struct Built {
    obj: Owned,
    tracked: bool,
}

impl<'py, 'v> Builder<'py, 'v> {
    /// For the values of a text of at most `text_length` characters, read with `max_depth`.
    pub(crate) fn new(
        py: Python<'py>,
        m: &'static Model,
        max_depth: usize,
        text_length: usize,
    ) -> PyResult<Self> {
        let shape = unsafe {
            let depth = Owned::new(
                py,
                ffi::PyLong_FromLongLong(!i64::try_from(max_depth).unwrap_or(i64::MAX)),
            )?;
            let length = 8 * (text_length as u64 + 1);
            let length = Owned::new(py, ffi::PyLong_FromUnsignedLongLong(length))?;
            let shape = Owned::new(py, ffi::PyTuple_New(2))?;
            ffi::PyTuple_SetItem(shape.0, 0, depth.take());
            ffi::PyTuple_SetItem(shape.0, 1, length.take());
            untrack(&shape, false);
            shape
        };
        // Never wait: another thread's parse may hold them while it runs Python code (a finalizer
        // during an allocation), and this one would wait with the GIL held.
        let kept = NAMES.try_lock().ok();
        Ok(Builder {
            py,
            m,
            shape,
            names: HashMap::new(),
            kept,
        })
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
                    let data = ffi::PyBytes_FromStringAndSize(
                        b.as_ptr().cast(),
                        b.len() as ffi::Py_ssize_t,
                    );
                    self.scalar(&m.bytes, m.bytes_data, data)
                }
                Value::Array(items) => {
                    let parts = self.tuple(items.as_slice())?;
                    let slots = [(m.array_items, parts.obj.0), (m.array_shape, self.shape.0)];
                    self.container(&m.array, &slots, parts.tracked)
                }
                Value::Record(r) => {
                    let parts = self.record(r.as_slice())?;
                    let slots = [
                        (m.record_fields, parts.obj.0),
                        (m.record_shape, self.shape.0),
                    ];
                    self.container(&m.record, &slots, parts.tracked)
                }
                Value::Variant { tag, args } => {
                    let tag = self.name(tag.as_str())?;
                    let parts = self.tuple(args.as_slice())?;
                    let shape = self.shape.0;
                    let slots = [
                        (m.variant_tag, tag.0),
                        (m.variant_args, parts.obj.0),
                        (m.variant_shape, shape),
                    ];
                    self.container(&m.variant, &slots, parts.tracked)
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
            Ok(Built {
                obj,
                tracked: false,
            })
        }
    }

    /// A container of class `c` with its slots set to `slots` (borrowed).
    /// `tracked`: whether any of its parts is tracked.
    unsafe fn container(&self, c: &Class, slots: &[(Obj, Obj)], tracked: bool) -> PyResult<Built> {
        unsafe {
            let obj = Owned::new(self.py, self.m.alloc(c))?;
            for &(slot, v) in slots {
                if self.m.set(obj.0, slot, v) != 0 {
                    return Err(PyErr::fetch(self.py));
                }
            }
            untrack(&obj, tracked);
            Ok(Built { obj, tracked })
        }
    }

    /// The items of an array or the arguments of a payload, as a tuple.
    unsafe fn tuple(&mut self, items: &'v [Value]) -> PyResult<Built> {
        unsafe {
            let t = empty_tuple(self.py, items.len())?;
            let mut tracked = false;
            for (i, x) in items.iter().enumerate() {
                let b = self.value(x)?;
                tracked |= b.tracked;
                ffi::PyTuple_SetItem(t.0, i as ffi::Py_ssize_t, b.obj.take());
            }
            let obj = if tracked { filled(t) } else { t };
            Ok(Built { obj, tracked })
        }
    }

    /// The fields of a record as a `MappingProxyType` over a dict.
    unsafe fn record(&mut self, fields: &'v [(String, Value)]) -> PyResult<Built> {
        unsafe {
            let d = Owned::new(self.py, ffi::PyDict_New())?;
            let mut tracked = false;
            for (k, x) in fields {
                let key = self.name(k)?;
                let b = self.value(x)?;
                tracked |= b.tracked;
                if ffi::PyDict_SetItem(d.0, key.0, b.obj.0) != 0 {
                    return Err(PyErr::fetch(self.py));
                }
            }
            // A dict of untracked values is untracked already (CPython's own rule). The view over it stays
            // tracked: its deallocator expects it to be. What holds it needn't be.
            untrack(&d, tracked);
            let proxy = Owned::new(self.py, ffi::PyDictProxy_New(d.0))?;
            Ok(Built {
                obj: proxy,
                tracked,
            })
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

/// A new tuple of `n` items to set. The garbage collector doesn't track it until it is [`filled`]: Python code that
/// runs meanwhile (a rule, a finalizer) can't find it half made.
pub(crate) fn empty_tuple(py: Python<'_>, n: usize) -> PyResult<Owned> {
    let t = Owned::new(py, unsafe { ffi::PyTuple_New(n as ffi::Py_ssize_t) })?;
    unsafe { untrack(&t, false) };
    Ok(t)
}

/// `t`, an [`empty_tuple`] whose items are all set, tracked like any other.
pub(crate) unsafe fn filled(t: Owned) -> Owned {
    unsafe {
        // The empty tuple is one object, which is never tracked.
        if ffi::PyTuple_Size(t.0) > 0 && ffi::PyObject_GC_IsTracked(t.0) == 0 {
            ffi::PyObject_GC_Track(t.0.cast());
        }
    }
    t
}

/// A result's text as a `str`, or the `MemoryError` (PyO3's own conversion of a `String` panics on it).
pub(crate) fn string<'py>(py: Python<'py>, s: &str) -> PyResult<Bound<'py, PyAny>> {
    unsafe { Bound::from_owned_ptr_or_err(py, text(s)) }
}

/// A new `str` (null on error).
#[inline]
unsafe fn text(s: &str) -> Obj {
    unsafe { ffi::PyUnicode_FromStringAndSize(s.as_ptr().cast(), s.len() as ffi::Py_ssize_t) }
}
