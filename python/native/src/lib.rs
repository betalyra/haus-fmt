//! haus._native: the native core of the Python package haus-fmt.
//!
//! Parsing, formatting, the value writers, the canonical form and decoding
//! with a schema (schema.rs), for haus/_accel.py and haus/_decode.py to call.
//! Every function returns None where it doesn't
//! produce the result itself: for text that isn't valid haus (or that the
//! Rust parser's narrower limits refuse, such as nesting deeper than 256),
//! for values that aren't as the constructors build them. The pure Python
//! code then runs, and raises its own error with its own message and
//! position: errors are always the pure code's, the native core only ever
//! returns what the pure code would return.

mod build;
mod model;
mod schema;
mod write;

use build::Builder;
use model::{Obj, model};
use pyo3::ffi;
use pyo3::prelude::*;
use pyo3::types::{PyBytes, PyList, PyString, PyTuple, PyType};

/// Texts at least this long are parsed without holding the GIL.
const DETACH_AT: usize = 16 * 1024;

/// The limits of the Rust parser for those of a `haus.Limits`: the same, but
/// a depth of at most the Rust parser's maximum, 256 (deeper text falls back
/// to the pure code, which reads up to 512 levels).
fn limits(
    max_depth: usize,
    max_number_length: usize,
    max_exponent: u64,
    max_text_length: usize,
) -> haus::Limits {
    haus::Limits {
        max_depth: max_depth.min(haus::MAX_SUPPORTED_DEPTH),
        max_number_length,
        // u64::MAX is no limit in Rust: one less is the largest that is one.
        max_exponent: max_exponent.min(u64::MAX - 1),
        max_text_length,
    }
}

/// Hands the six value classes (haus/_value.py) to the native core, once.
#[pyfunction]
fn setup(
    number: &Bound<'_, PyType>,
    string: &Bound<'_, PyType>,
    bytes: &Bound<'_, PyType>,
    array: &Bound<'_, PyType>,
    record: &Bound<'_, PyType>,
    variant: &Bound<'_, PyType>,
) -> PyResult<()> {
    model::setup([number, string, bytes, array, record, variant])
}

/// The UTF-8 of a `str` (a copy) or of `bytes`, if it is UTF-8; None otherwise
/// (a `str` with a lone surrogate, bytes that aren't UTF-8, anything else).
enum Source<'py> {
    Str(Bound<'py, PyBytes>),
    Bytes(Bound<'py, PyBytes>),
}

impl<'py> Source<'py> {
    fn of(text: &Bound<'py, PyAny>) -> Option<Source<'py>> {
        if let Ok(s) = text.cast::<PyString>() {
            let utf8 = unsafe { ffi::PyUnicode_AsUTF8String(s.as_ptr()) };
            if utf8.is_null() {
                // A lone surrogate: invalid-utf8, which the pure code reports.
                unsafe { ffi::PyErr_Clear() };
                return None;
            }
            return Some(Source::Str(unsafe {
                Bound::from_owned_ptr(text.py(), utf8).cast_into_unchecked()
            }));
        }
        text.cast_exact::<PyBytes>()
            .ok()
            .map(|b| Source::Bytes(b.clone()))
    }

    fn text(&self) -> Option<&str> {
        match self {
            // Python's own encoder made it: UTF-8.
            Source::Str(b) => Some(unsafe { std::str::from_utf8_unchecked(b.as_bytes()) }),
            Source::Bytes(b) => std::str::from_utf8(b.as_bytes()).ok(),
        }
    }
}

/// Runs `f` on the text, without the GIL if the text is long.
fn on_text<T: Send>(py: Python<'_>, text: &str, f: impl FnOnce(&str) -> T + Send) -> T {
    if text.len() >= DETACH_AT {
        py.detach(|| f(text))
    } else {
        f(text)
    }
}

/// The values of a file (`Parser.parse_sequence`), or None.
#[pyfunction]
fn parse<'py>(
    py: Python<'py>,
    text: &Bound<'py, PyAny>,
    max_depth: usize,
    max_number_length: usize,
    max_exponent: u64,
    max_text_length: usize,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let m = model(py)?;
    let Some(source) = Source::of(text) else {
        return Ok(None);
    };
    let Some(src) = source.text() else {
        return Ok(None);
    };
    let limits = limits(max_depth, max_number_length, max_exponent, max_text_length);
    let Ok(values) = on_text(py, src, |src| haus::parse_with(src, &limits)) else {
        return Ok(None);
    };
    Builder::new(py, m, max_depth, src.len())?
        .list(&values)
        .map(Some)
}

/// `haus.format`, or None. `indent` is at most 16, as the caller checked.
#[pyfunction]
#[allow(clippy::too_many_arguments)]
fn format<'py>(
    py: Python<'py>,
    text: &Bound<'py, PyAny>,
    style: &str,
    indent: usize,
    width: usize,
    stream: bool,
    max_depth: usize,
    max_number_length: usize,
    max_exponent: u64,
    max_text_length: usize,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let style = match style {
        "pretty" => haus::Style::Pretty,
        "compact" => haus::Style::Compact,
        "minimised" => haus::Style::Minimised,
        _ => return Ok(None),
    };
    let Some(source) = Source::of(text) else {
        return Ok(None);
    };
    let Some(src) = source.text() else {
        return Ok(None);
    };
    let options = haus::FormatOptions {
        style,
        indent,
        width,
        stream,
        limits: limits(max_depth, max_number_length, max_exponent, max_text_length),
    };
    if options.check().is_err() {
        return Ok(None);
    }
    on_text(py, src, |src| haus::format(src, &options).ok())
        .map(|out| build::string(py, &out))
        .transpose()
}

/// `haus.has_comments`, or None.
#[pyfunction]
fn has_comments(
    py: Python<'_>,
    text: &Bound<'_, PyAny>,
    max_depth: usize,
    max_number_length: usize,
    max_exponent: u64,
    max_text_length: usize,
) -> Option<bool> {
    let source = Source::of(text)?;
    let src = source.text()?;
    let limits = limits(max_depth, max_number_length, max_exponent, max_text_length);
    on_text(py, src, |src| haus::has_comments(src, &limits).ok())
}

/// `haus.canonical`, or None.
#[pyfunction]
fn canonical<'py>(
    py: Python<'py>,
    value: &Bound<'py, PyAny>,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let m = model(py)?;
    unsafe { write::canonical(m, value.as_ptr() as Obj) }
        .map(|out| build::string(py, &out))
        .transpose()
}

/// `stringify_all` of a tuple of values, or, without `file`, `stringify` of
/// the one in it; or None.
#[pyfunction]
#[allow(clippy::too_many_arguments)]
fn stringify<'py>(
    py: Python<'py>,
    values: &Bound<'py, PyTuple>,
    style: &str,
    indent: usize,
    width: i64,
    stream: bool,
    max_text_length: usize,
    file: bool,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let m = model(py)?;
    let (pretty, minimised) = match style {
        "pretty" => (true, false),
        "compact" => (false, false),
        "minimised" => (false, true),
        _ => return Ok(None),
    };
    let options = write::Options {
        pretty,
        minimised,
        indent,
        width,
        stream,
        max_text_length,
        file,
    };
    unsafe { write::stringify(m, values.as_ptr(), &options) }
        .map(|out| build::string(py, &out))
        .transpose()
}

/// Hands the host classes (haus/_host.py) to the native core, once, after `setup`.
#[pyfunction]
fn setup_schema(
    py: Python<'_>,
    some: &Bound<'_, PyType>,
    nothing: &Bound<'_, PyType>,
    tagged: &Bound<'_, PyType>,
    unknown: &Bound<'_, PyType>,
    secret: &Bound<'_, PyType>,
) -> PyResult<()> {
    schema::setup(model(py)?, [some, nothing, tagged, unknown, secret])
}

/// The native plan of a type (`_plan_nodes` in haus/_decode.py), or None if it has a node the native
/// core doesn't decode.
#[pyfunction]
fn schema_plan(nodes: &Bound<'_, PyList>) -> PyResult<Option<schema::Plan>> {
    schema::plan(nodes)
}

/// `SchemaType.parse`: the text's one value decoded with the plan, or None (the pure code then parses
/// and decodes, and raises its error).
#[pyfunction]
fn schema_parse<'py>(
    py: Python<'py>,
    plan: &Bound<'py, schema::Plan>,
    text: &Bound<'py, PyAny>,
    max_depth: usize,
    max_number_length: usize,
    max_exponent: u64,
    max_text_length: usize,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let m = model(py)?;
    let Some(source) = Source::of(text) else {
        return Ok(None);
    };
    let Some(src) = source.text() else {
        return Ok(None);
    };
    let limits = limits(max_depth, max_number_length, max_exponent, max_text_length);
    let Ok(values) = on_text(py, src, |src| haus::parse_with(src, &limits)) else {
        return Ok(None);
    };
    let [root] = values.as_slice() else {
        return Ok(None);
    };
    schema::run(
        py,
        m,
        plan.get(),
        schema::Val::R(root),
        limits.max_depth,
        src.len(),
    )
}

/// `SchemaType.decode` of a value object, or None.
#[pyfunction]
fn schema_decode<'py>(
    py: Python<'py>,
    plan: &Bound<'py, schema::Plan>,
    value: &Bound<'py, PyAny>,
    max_depth: usize,
) -> PyResult<Option<Bound<'py, PyAny>>> {
    let m = model(py)?;
    // A value may be deeper than these limits allow: the pure code says so, or works out how deep it is.
    let Some((depth, _)) = (unsafe { m.shape(value.as_ptr()) }) else {
        return Ok(None);
    };
    if max_depth > haus::MAX_SUPPORTED_DEPTH || depth.most() > max_depth as u64 {
        return Ok(None);
    }
    schema::run(
        py,
        m,
        plan.get(),
        schema::Val::P(value.as_ptr()),
        max_depth,
        0,
    )
}

#[pymodule]
fn _native(m: &Bound<'_, PyModule>) -> PyResult<()> {
    m.add_function(wrap_pyfunction!(setup, m)?)?;
    m.add_function(wrap_pyfunction!(setup_schema, m)?)?;
    m.add_function(wrap_pyfunction!(schema_plan, m)?)?;
    m.add_function(wrap_pyfunction!(schema_parse, m)?)?;
    m.add_function(wrap_pyfunction!(schema_decode, m)?)?;
    m.add_class::<schema::Plan>()?;
    m.add_function(wrap_pyfunction!(parse, m)?)?;
    m.add_function(wrap_pyfunction!(format, m)?)?;
    m.add_function(wrap_pyfunction!(has_comments, m)?)?;
    m.add_function(wrap_pyfunction!(canonical, m)?)?;
    m.add_function(wrap_pyfunction!(stringify, m)?)?;
    Ok(())
}
