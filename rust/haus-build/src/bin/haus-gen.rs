//! Code generation for languages without build scripts.
//!
//!     haus-gen roc SCHEMA --module NAME [--out FILE] [--root DIR] [--package DIR=ALIAS]... [--packages DIR]... [--codec ID=MODULE]... [--codec-for NAME=MODULE]... [--json]
//!     haus-gen roc-package DIR [--out FILE] [--package DIR=ALIAS]... [--packages DIR]... [--json]
//!     haus-gen roc-std MODULE [--out FILE]
//!
//! `roc-std` writes the haus Roc package's module of a standard module
//! (spec §13.2): `std/time` (`StdTime`, its rules, which `Decode.time`
//! checks the built-in std/time types with) or `std/uuid` (`StdUuid`, its
//! types, which generated code imports as `haus.StdUuid`).
//!
//! `--root DIR`: the build's root (spec §13.3), a directory that contains
//! SCHEMA, which its relative imports stay inside; by default SCHEMA's real
//! directory. A relative DIR is relative to SCHEMA's real directory. The ids
//! of the schema's types are their files' paths from it (`./order#Order`,
//! spec §13.3), as in every binding.
//! `--package DIR=ALIAS`: a schema package (its directory), and the alias the
//! Roc app or package imports its Roc package under. `--packages DIR`: the
//! schema packages in DIR (its subdirectories with a `package.haus`), each
//! under the last part of its name (`money` for `@haus-fmt/money`).
//! Packages are looked for only among these. `--codec ID=MODULE`: the Roc module MODULE is the codec
//! for the type with this id: a module of the app (`Cents`) or of a package
//! (`money.Money`). `--codec-for NAME=MODULE`: the same for the type called
//! NAME in the schema (one it defines or imports), whatever its id: for the
//! app's own types, so that no file path is written. A codec runs after the type's schema is checked, its
//! rule included, and carries no rule. Without `--out`, the module is written to
//! standard output. The files a schema imports (`import ./common (Address)`)
//! get modules of their own (`OrderCommon` for the module `Order`), written
//! next to `--out`, which they then need; so do the packages' types that a
//! codec's type is inside (`OrderAcmeOrders`, spec §13.4), which is why
//! every package the schema reaches is given. `--without-attributes` leaves the
//! schema's attributes out, for tests that they don't matter (spec §15).
//! `--json` also generates each type's schema-based JSON reader and writer
//! (`from_json_<name>`, `to_json_<name>`, spec §16.3).
//!
//! Every type's rule in the rule language (spec/rules.md), in the schema
//! and the packages and standard modules it reaches, is checked by the
//! generated code. The schema's warnings go to standard error.

use haus_build::roc::RocConfig;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::{env, fs};

const USAGE: &str =
    "usage: haus-gen roc SCHEMA --module NAME [--out FILE] [--root DIR] [--package DIR=ALIAS]... [--packages DIR]... [--codec ID=MODULE]... [--codec-for NAME=MODULE]... [--json]
       haus-gen roc-package DIR [--out FILE] [--package DIR=ALIAS]... [--packages DIR]... [--json]
       haus-gen roc-std MODULE [--out FILE]";

fn main() -> ExitCode {
    match run(&env::args().skip(1).collect::<Vec<_>>()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("haus-gen: {e}");
            ExitCode::FAILURE
        }
    }
}

/// The command line, parsed.
#[derive(Default)]
struct Args {
    config: RocConfig,
    module: Option<String>,
    out: Option<PathBuf>,
    /// The schema's warnings are about its attributes, which are left out.
    quiet: bool,
}

fn run(args: &[String]) -> Result<(), String> {
    let [command, input, flags @ ..] = args else { return Err(USAGE.into()) };
    let mut flags = flags.iter();
    let mut args = Args::default();
    while let Some(flag) = flags.next() {
        if flag == "--without-attributes" {
            args.config = args.config.without_attributes();
            args.quiet = true;
            continue;
        }
        if flag == "--json" {
            args.config = args.config.json();
            continue;
        }
        let value = flags.next().ok_or_else(|| format!("{flag} needs a value"))?;
        match flag.as_str() {
            "--module" => args.module = Some(value.clone()),
            "--out" => args.out = Some(value.into()),
            "--package" => {
                let (dir, alias) = value.split_once('=').ok_or("--package takes DIR=ALIAS")?;
                args.config = args.config.package(dir, alias);
            }
            "--packages" => args.config = args.config.folder(value),
            "--root" => args.config = args.config.root(value),
            "--codec" => {
                let (id, module) = value.split_once('=').ok_or("--codec takes ID=MODULE")?;
                args.config = args.config.codec(id, module);
            }
            "--codec-for" => {
                let (name, module) = value.split_once('=').ok_or("--codec-for takes NAME=MODULE")?;
                args.config = args.config.codec_for(name, module);
            }
            _ => return Err(format!("unknown flag {flag}\n{USAGE}")),
        }
    }
    let modules = match command.as_str() {
        "roc" => {
            let schema = Path::new(input);
            let module = args.module.ok_or("--module is required")?;
            // Loaded first: the schema file is checked to be a regular file before it is read again here.
            let loaded = args.config.modules(schema, &module);
            if loaded.is_ok() && !args.quiet {
                let text = fs::read_to_string(schema).map_err(|e| format!("{}: {e}", schema.display()))?;
                for w in haus_build::check(&text).unwrap_or_default() {
                    eprintln!("haus-gen: warning: {}:{w}", schema.display());
                }
            }
            loaded
        }
        "roc-package" => args.config.generate_package(Path::new(input)).map(|module| vec![module]),
        "roc-std" => haus_build::roc::std_module(input).map(|code| vec![(input.clone(), code)]),
        _ => return Err(USAGE.into()),
    }
    .map_err(|e| e.to_string())?;
    match (args.out, modules.as_slice()) {
        (None, [(_, code)]) => io::stdout().write_all(code.as_bytes()).map_err(|e| e.to_string()),
        (None, _) => Err("the schema imports other files, which get modules of their own: give --out, \
             and they are written next to it"
            .into()),
        (Some(out), [(_, root), others @ ..]) => {
            let dir = out.parent().unwrap_or(Path::new(""));
            let write = |path: &Path, code: &str| fs::write(path, code).map_err(|e| format!("{}: {e}", path.display()));
            write(&out, root)?;
            others.iter().try_for_each(|(name, code)| write(&dir.join(format!("{name}.roc")), code))
        }
        (Some(_), []) => Ok(()),
    }
}
