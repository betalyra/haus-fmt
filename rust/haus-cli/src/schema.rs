//! `haus schema report`: what a schema costs to load, and its rules to check
//! (spec §14, "The compile report"; its lines are those of test-suite/rules/formats.md,
//! Appendix B).

use crate::check::explicit;
use crate::cli::{Color, ReportArgs};
use crate::diagnostic::{Diagnostic, Severity};
use crate::input;
use crate::output::{self, Status};
use haus_schema::{Options, Schema, compile_report};
use std::io::stderr;

pub fn report(args: &ReportArgs, color: Color) -> Status {
    let packages = match explicit(&args.packages) {
        Ok(packages) => packages,
        Err(failure) => return output::fail(failure.message),
    };
    let text = match input::read_linked(&args.file) {
        Ok(text) => text,
        Err(e) => return output::fail(format!("cannot read {}: {e}", output::name(&args.file))),
    };
    let schema = Schema::load_with(&args.file, &Options { packages: &packages, ..Options::default() });
    if let Err(e) = &schema {
        let renderer = output::renderer(output::colored(color, &stderr()));
        let diagnostic = Diagnostic::schema(e, Severity::Error, text.as_deref());
        output::eprint(&(diagnostic.render(&output::shown(&args.file), &renderer) + "\n"));
    }
    match output::print(&(compile_report(&schema).join("\n") + "\n")) {
        Err(e) => output::fail(e),
        Ok(()) if schema.is_err() => Status::Invalid,
        Ok(()) => Status::Ok,
    }
}
