//! `haus canonical` and `haus hash` (spec §12), on a stream: values are
//! handled as they are read, so memory stays bounded by the largest value.
//! When the input may come slowly (a pipe, a terminal, a FIFO), what was
//! written for the values so far is flushed before waiting for more.

use crate::cli::{CanonicalArgs, Color, HashArgs, LimitArgs};
use crate::diagnostic::Diagnostic;
use crate::highlight::highlight;
use crate::input::STDIN;
use crate::output::{self, Status};
use crate::pieces::{self, Pieces};
use haus::Value;
use std::fs::File;
use std::io::{self, BufWriter, IsTerminal, Read, Write, stderr, stdout};
use std::path::Path;

/// Print each value's canonical form on its own line, colored on a terminal.
pub fn canonical(args: &CanonicalArgs, color: Color) -> Status {
    let colored = output::colored(color, &stdout());
    each_value(args.file.as_deref(), &args.limits, color, |out, v| match colored {
        true => writeln!(out, "{}", highlight(&haus::canonical(v))),
        false => writeln!(out, "{}", haus::canonical(v)),
    })
}

/// Print `hashAll` of the values, or with --each the hash of each value.
pub fn hash(args: &HashArgs, color: Color) -> Status {
    let file = args.file.as_deref();
    if args.each {
        return each_value(file, &args.limits, color, |out, v| writeln!(out, "{}", haus::hash(v)));
    }
    let Input { name, input, .. } = match open(file) {
        Ok(input) => input,
        Err(status) => return status,
    };
    let mut failed = None;
    let pieces = Pieces::new(input, stream_options(&args.limits));
    let values = pieces.map_while(|piece| piece.map_err(|e| failed = Some(e)).ok()).flat_map(|piece| piece.values);
    let hash = haus::hash_all(values);
    match failed {
        None => output::print(&format!("{hash}\n")).map_or_else(output::fail, |()| Status::Ok),
        Some(e) => unread(&e, &name, color),
    }
}

/// What the values are read from.
struct Input {
    name: String,
    input: Box<dyn Read>,
    /// The input may come slowly: a pipe, a terminal, a FIFO.
    live: bool,
}

/// Opens `file` (None or `-`: standard input), or says why it can't be.
fn open(file: Option<&Path>) -> Result<Input, Status> {
    match file.filter(|f| *f != Path::new("-")) {
        Some(path) => match File::open(path) {
            Ok(f) => {
                let live = !pieces::is_file(&f);
                Ok(Input { name: output::name(path), input: Box::new(f), live })
            }
            Err(e) => Err(output::fail(format!("cannot read {}: {e}", output::shown(path)))),
        },
        None if file.is_none() && io::stdin().is_terminal() => {
            Err(output::fail("no input: give a FILE, or pipe the data in (`-` reads standard input)"))
        }
        None => {
            Ok(Input { name: STDIN.to_owned(), input: Box::new(io::stdin().lock()), live: !pieces::stdin_is_file() })
        }
    }
}

fn stream_options(limits: &LimitArgs) -> haus::stream::Options {
    haus::stream::Options { limits: limits.limits(), ..Default::default() }
}

/// Reports the error the stream in `name` ended with, on standard error.
fn unread(e: &haus::Error, name: &str, color: Color) -> Status {
    match e {
        haus::Error::Syntax(e) => {
            let renderer = output::renderer(output::colored(color, &stderr()));
            output::eprint(&format!("{}\n", Diagnostic::syntax(e, None).render(name, &renderer)));
            Status::Invalid
        }
        e => output::fail(format!("cannot read {name}: {e}")),
    }
}

/// Read the stream in `file` (None or `-`: standard input), calling `value`
/// for each value. A syntax error is reported on standard error; what was
/// written before it stays written.
fn each_value(
    file: Option<&Path>,
    limits: &LimitArgs,
    color: Color,
    mut value: impl FnMut(&mut dyn Write, &Value) -> io::Result<()>,
) -> Status {
    let Input { name, input, live } = match open(file) {
        Ok(input) => input,
        Err(status) => return status,
    };
    let mut out = BufWriter::new(io::stdout().lock());
    let mut pieces = Pieces::new(input, stream_options(limits));
    let written = loop {
        if live
            && pieces.waiting()
            && let Err(e) = out.flush()
        {
            break Err(e);
        }
        let piece = match pieces.next() {
            None => break Ok(()),
            Some(Ok(piece)) => piece,
            Some(Err(e)) => {
                let _ = out.flush();
                return unread(&e, &name, color);
            }
        };
        if let Err(e) = piece.values.iter().try_for_each(|v| value(&mut out, v)) {
            break Err(e);
        }
    };
    match written.and_then(|()| out.flush()) {
        Ok(()) => Status::Ok,
        Err(e) if e.kind() == io::ErrorKind::BrokenPipe => Status::Ok,
        Err(e) => output::fail(e),
    }
}
