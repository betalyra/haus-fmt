//! The package's value classes (haus/_value.py) as the native core makes and
//! reads them, through the stable ABI only.
//!
//! The classes are frozen dataclasses with slots. The pure code makes a value
//! with `object.__new__` and sets its slots with their member descriptors'
//! `__set__`; this does the same at the C level: the class's `tp_alloc`, and
//! the descriptors' `tp_descr_set` / `tp_descr_get`, looked up once in
//! [`setup`]. A record's `fields` is a `MappingProxyType` over a `dict`: the
//! dict is reached through the proxy's `tp_traverse` (what `gc.get_referents`
//! does), so reading a record copies nothing.

use pyo3::exceptions::PyTypeError;
use pyo3::ffi;
use pyo3::prelude::*;
use pyo3::sync::PyOnceLock;
use pyo3::types::PyType;
use std::os::raw::{c_int, c_void};
use std::ptr;

/// A Python object, borrowed or owned as the function that has it says.
pub(crate) type Obj = *mut ffi::PyObject;

/// One of the value classes and the function that allocates its instances.
pub(crate) struct Class {
    pub(crate) ty: *mut ffi::PyTypeObject,
    alloc: ffi::allocfunc,
}

/// The value classes, their slots' member descriptors, and what reads and
/// writes those.
pub(crate) struct Model {
    /// Strong references to everything below, which keep it alive.
    _keep: Vec<Py<PyAny>>,
    pub(crate) number: Class,
    pub(crate) string: Class,
    pub(crate) bytes: Class,
    pub(crate) array: Class,
    pub(crate) record: Class,
    pub(crate) variant: Class,
    pub(crate) number_text: Obj,
    pub(crate) string_value: Obj,
    pub(crate) bytes_data: Obj,
    pub(crate) array_items: Obj,
    pub(crate) array_shape: Obj,
    pub(crate) record_fields: Obj,
    pub(crate) record_shape: Obj,
    pub(crate) variant_tag: Obj,
    pub(crate) variant_args: Obj,
    pub(crate) variant_shape: Obj,
    get: ffi::descrgetfunc,
    set: ffi::descrsetfunc,
    /// The type of the slots' member descriptors.
    pub(crate) member: *mut ffi::PyTypeObject,
    proxy: *mut ffi::PyTypeObject,
    proxy_traverse: ffi::traverseproc,
}

// The pointers are to immortal-enough objects held by `_keep`, used only with
// the GIL held (the module is not built for free-threaded Python: abi3).
unsafe impl Send for Model {}
unsafe impl Sync for Model {}

static MODEL: PyOnceLock<Model> = PyOnceLock::new();

/// The model, once [`setup`] has run.
pub(crate) fn model(py: Python<'_>) -> PyResult<&'static Model> {
    MODEL
        .get(py)
        .ok_or_else(|| PyTypeError::new_err("haus._native: setup() has not run"))
}

/// Looks up what the native core needs of the six value classes.
pub(crate) fn setup(classes: [&Bound<'_, PyType>; 6]) -> PyResult<()> {
    let py = classes[0].py();
    if MODEL.get(py).is_some() {
        return Ok(());
    }
    let mut keep: Vec<Py<PyAny>> = Vec::new();
    let [number, string, bytes, array, record, variant] = classes;
    let mut descr = |cls: &Bound<'_, PyType>, name: &str| -> PyResult<Obj> {
        let d = cls.getattr("__dict__")?.get_item(name)?;
        let p = d.as_ptr();
        keep.push(d.unbind());
        Ok(p)
    };
    let number_text = descr(number, "text")?;
    let string_value = descr(string, "value")?;
    let bytes_data = descr(bytes, "data")?;
    let array_items = descr(array, "items")?;
    let array_shape = descr(array, "_shape")?;
    let record_fields = descr(record, "fields")?;
    let record_shape = descr(record, "_shape")?;
    let variant_tag = descr(variant, "tag")?;
    let variant_args = descr(variant, "args")?;
    let variant_shape = descr(variant, "_shape")?;
    // Every slot's descriptor is a member descriptor: one type, one get and set.
    let member = unsafe { ffi::Py_TYPE(number_text) };
    for d in [
        string_value,
        bytes_data,
        array_items,
        array_shape,
        record_fields,
        record_shape,
        variant_tag,
        variant_args,
        variant_shape,
    ] {
        if unsafe { ffi::Py_TYPE(d) } != member {
            return Err(PyTypeError::new_err(
                "haus._native: a value class's slots aren't member descriptors",
            ));
        }
    }
    let get = unsafe { ffi::PyType_GetSlot(member, ffi::Py_tp_descr_get) };
    let set = unsafe { ffi::PyType_GetSlot(member, ffi::Py_tp_descr_set) };
    let proxy = py
        .import("types")?
        .getattr("MappingProxyType")?
        .cast_into::<PyType>()?;
    let proxy_ptr = proxy.as_type_ptr();
    let traverse = unsafe { ffi::PyType_GetSlot(proxy_ptr, ffi::Py_tp_traverse) };
    keep.push(proxy.into_any().unbind());
    if get.is_null() || set.is_null() || traverse.is_null() {
        return Err(PyTypeError::new_err(
            "haus._native: no descriptor or traverse slot",
        ));
    }
    let m = Model {
        number: class(number, &mut keep)?,
        string: class(string, &mut keep)?,
        bytes: class(bytes, &mut keep)?,
        array: class(array, &mut keep)?,
        record: class(record, &mut keep)?,
        variant: class(variant, &mut keep)?,
        _keep: keep,
        number_text,
        string_value,
        bytes_data,
        array_items,
        array_shape,
        record_fields,
        record_shape,
        variant_tag,
        variant_args,
        variant_shape,
        get: unsafe { std::mem::transmute::<*mut c_void, ffi::descrgetfunc>(get) },
        set: unsafe { std::mem::transmute::<*mut c_void, ffi::descrsetfunc>(set) },
        member,
        proxy: proxy_ptr,
        proxy_traverse: unsafe { std::mem::transmute::<*mut c_void, ffi::traverseproc>(traverse) },
    };
    let _ = MODEL.set(py, m);
    Ok(())
}

/// A class and the function that allocates its instances (kept alive in `keep`).
pub(crate) fn class(cls: &Bound<'_, PyType>, keep: &mut Vec<Py<PyAny>>) -> PyResult<Class> {
    let ty = cls.as_type_ptr();
    let alloc = unsafe { ffi::PyType_GetSlot(ty, ffi::Py_tp_alloc) };
    if alloc.is_null() {
        return Err(PyTypeError::new_err(
            "haus._native: a class has no tp_alloc",
        ));
    }
    keep.push(cls.clone().into_any().unbind());
    Ok(Class {
        ty,
        alloc: unsafe { std::mem::transmute::<*mut c_void, ffi::allocfunc>(alloc) },
    })
}

/// Stores the first object `tp_traverse` visits in `*arg`, and stops.
unsafe extern "C" fn first_referent(o: Obj, arg: *mut c_void) -> c_int {
    unsafe { *(arg as *mut Obj) = o };
    1
}

/// What a value is, its parts borrowed from it.
pub(crate) enum View<'a> {
    Number(&'a str),
    String(&'a str),
    Bytes(&'a [u8]),
    /// The items: a tuple.
    Array(Obj),
    /// The fields: a dict.
    Record(Obj),
    /// The tag and the arguments: a tuple.
    Variant(&'a str, Obj),
}

impl Model {
    /// A new instance of `c`, its slots empty: `object.__new__(c)`.
    #[inline]
    pub(crate) unsafe fn alloc(&self, c: &Class) -> Obj {
        unsafe { (c.alloc)(c.ty, 0) }
    }

    /// Sets the slot of descriptor `d` of `obj` to `v` (borrowed): `d.__set__(obj, v)`.
    #[inline]
    pub(crate) unsafe fn set(&self, obj: Obj, d: Obj, v: Obj) -> c_int {
        unsafe { (self.set)(d, obj, v) }
    }

    /// The slot of descriptor `d` of `obj`, borrowed (`obj` holds it), or null.
    #[inline]
    pub(crate) unsafe fn slot(&self, obj: Obj, d: Obj) -> Obj {
        unsafe {
            let v = (self.get)(d, obj, ffi::Py_TYPE(obj).cast());
            if v.is_null() {
                ffi::PyErr_Clear();
            } else {
                ffi::Py_DECREF(v);
            }
            v
        }
    }

    /// What `v` is, if it is one of the value classes with slots of the
    /// types the constructors give them; None for anything else (something
    /// changed after it was built, or not a value), which the pure code
    /// handles.
    pub(crate) unsafe fn view<'a>(&self, v: Obj) -> Option<View<'a>> {
        unsafe {
            let ty = ffi::Py_TYPE(v);
            if ty == self.string.ty {
                return utf8(self.slot(v, self.string_value)).map(View::String);
            }
            if ty == self.number.ty {
                return utf8(self.slot(v, self.number_text)).map(View::Number);
            }
            if ty == self.record.ty {
                return self
                    .dict(self.slot(v, self.record_fields))
                    .map(View::Record);
            }
            if ty == self.array.ty {
                return tuple(self.slot(v, self.array_items)).map(View::Array);
            }
            if ty == self.variant.ty {
                let tag = utf8(self.slot(v, self.variant_tag))?;
                return tuple(self.slot(v, self.variant_args)).map(|args| View::Variant(tag, args));
            }
            if ty == self.bytes.ty {
                let data = self.slot(v, self.bytes_data);
                if data.is_null() || ffi::PyBytes_CheckExact(data) == 0 {
                    return None;
                }
                let mut p: *mut std::os::raw::c_char = ptr::null_mut();
                let mut n: ffi::Py_ssize_t = 0;
                if ffi::PyBytes_AsStringAndSize(data, &mut p, &mut n) != 0 {
                    ffi::PyErr_Clear();
                    return None;
                }
                return Some(View::Bytes(std::slice::from_raw_parts(
                    p.cast::<u8>(),
                    n as usize,
                )));
            }
            None
        }
    }

    /// Whether `v` is a record.
    #[inline]
    pub(crate) unsafe fn is_record(&self, v: Obj) -> bool {
        unsafe { ffi::Py_TYPE(v) == self.record.ty }
    }

    /// The shape a container recorded when it was built (`Shape` in haus/_value.py): its depth and the
    /// length of its canonical form, or bounds of them; a depth of 0 and any length for a scalar; None if
    /// it isn't a value.
    pub(crate) unsafe fn shape(&self, v: Obj) -> Option<(Depth, u64)> {
        unsafe {
            let ty = ffi::Py_TYPE(v);
            let d = if ty == self.array.ty {
                self.array_shape
            } else if ty == self.record.ty {
                self.record_shape
            } else if ty == self.variant.ty {
                self.variant_shape
            } else if ty == self.number.ty || ty == self.string.ty || ty == self.bytes.ty {
                return Some((Depth::AtMost(0), u64::MAX));
            } else {
                return None;
            };
            let shape = tuple(self.slot(v, d))?;
            if tuple_len(shape) != 2 {
                return None;
            }
            let depth = integer(tuple_item(shape, 0))?;
            let length = integer(tuple_item(shape, 1))?;
            // `~d`: at most `d`.
            let depth = if depth < 0 {
                Depth::AtMost(!depth as u64)
            } else {
                Depth::Exactly(depth as u64)
            };
            Some((depth, u64::try_from(length).ok()?))
        }
    }

    /// The dict of a `MappingProxyType` over an exact dict, borrowed.
    unsafe fn dict(&self, proxy: Obj) -> Option<Obj> {
        unsafe {
            if proxy.is_null() || ffi::Py_TYPE(proxy) != self.proxy {
                return None;
            }
            let mut found: Obj = ptr::null_mut();
            (self.proxy_traverse)(proxy, first_referent, (&mut found as *mut Obj).cast());
            (!found.is_null() && ffi::PyDict_CheckExact(found) != 0).then_some(found)
        }
    }
}

/// The depth a value recorded. With `Exactly`, the length beside it is exact too.
#[derive(Clone, Copy)]
pub(crate) enum Depth {
    Exactly(u64),
    AtMost(u64),
}

impl Depth {
    pub(crate) fn most(self) -> u64 {
        match self {
            Depth::Exactly(n) | Depth::AtMost(n) => n,
        }
    }
}

/// An exact `int` of 64 bits; None for anything else.
unsafe fn integer(n: Obj) -> Option<i64> {
    unsafe {
        if n.is_null() || ffi::PyLong_CheckExact(n) == 0 {
            return None;
        }
        let x = ffi::PyLong_AsLongLong(n);
        if x == -1 && !ffi::PyErr_Occurred().is_null() {
            ffi::PyErr_Clear();
            return None;
        }
        Some(x)
    }
}

/// The UTF-8 text of an exact `str`, borrowed from it (CPython keeps it with
/// the string); None for anything else, and for a string with a lone
/// surrogate, which has no UTF-8 form.
#[inline]
pub(crate) unsafe fn utf8<'a>(s: Obj) -> Option<&'a str> {
    unsafe {
        if s.is_null() || ffi::PyUnicode_CheckExact(s) == 0 {
            return None;
        }
        let mut n: ffi::Py_ssize_t = 0;
        let p = ffi::PyUnicode_AsUTF8AndSize(s, &mut n);
        if p.is_null() {
            ffi::PyErr_Clear();
            return None;
        }
        Some(std::str::from_utf8_unchecked(std::slice::from_raw_parts(
            p.cast::<u8>(),
            n as usize,
        )))
    }
}

/// `t` if it is an exact tuple.
#[inline]
unsafe fn tuple(t: Obj) -> Option<Obj> {
    unsafe { (!t.is_null() && ffi::PyTuple_CheckExact(t) != 0).then_some(t) }
}

/// The length of a tuple.
#[inline]
pub(crate) unsafe fn tuple_len(t: Obj) -> usize {
    unsafe { ffi::PyTuple_Size(t) as usize }
}

/// Item `i` of a tuple, borrowed (the stable ABI has no pointer to the items).
#[inline]
pub(crate) unsafe fn tuple_item(t: Obj, i: usize) -> Obj {
    unsafe { ffi::PyTuple_GetItem(t, i as ffi::Py_ssize_t) }
}

/// The number of entries of a dict.
#[inline]
pub(crate) unsafe fn dict_len(d: Obj) -> usize {
    unsafe { ffi::PyDict_Size(d).max(0) as usize }
}

/// The fields of a dict in order, borrowed: (key, value), the keys exact
/// `str`s; None if a key isn't one.
pub(crate) unsafe fn dict_fields<'a>(d: Obj) -> Option<Vec<(&'a str, Obj)>> {
    unsafe {
        let mut out = Vec::with_capacity(dict_len(d));
        let mut pos: ffi::Py_ssize_t = 0;
        let mut k: Obj = ptr::null_mut();
        let mut v: Obj = ptr::null_mut();
        while ffi::PyDict_Next(d, &mut pos, &mut k, &mut v) != 0 {
            out.push((utf8(k)?, v));
        }
        Some(out)
    }
}
