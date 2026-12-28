//! Rust types from haus schemas, generated in `build.rs`.
//!
//! An application:
//!
//! ```no_run
//! // build.rs
//! haus_build::Config::new()
//!     .codec("@haus-fmt/money@1#Money", "crate::codecs::Cents")
//!     .compile("src/order.schema.haus")
//!     .unwrap();
//! ```
//!
//! ```ignore
//! // src/main.rs
//! mod order { haus::include_schema!("order"); }
//! let order: order::Root = haus::from_str(&text)?;
//! ```
//!
//! A schema package (`package.haus` and `schema.haus` next to `Cargo.toml`,
//! and `links = "<library name>"` in it) calls [`package`] instead, and its
//! `lib.rs` includes the types with `haus::include_schema!("schema")`. Crates
//! that depend on it directly can then `import @org/name (…)`: the package's
//! types are its crate's types (`haus_money::Money`), and their ids are the
//! same in every language (`@haus-fmt/money@1#Money`). Generated code names
//! the crate by its `links`: don't rename schema package dependencies.
//!
//! Nothing is searched: Cargo resolves the crates, checks their version
//! ranges, and tells a build script where the packages of its crate's direct
//! dependencies are (`DEP_<LINKS>_HAUS_PACKAGE`). So a crate's own schemas
//! import the packages of its direct dependencies; one that only a dependency
//! depends on is `import-not-found` until it is added to `[dependencies]`.
//! The official packages are the crates `haus-fmt-money`, `haus-fmt-geo` and
//! `haus-fmt-net`.
//!
//! [`package`] stops the build of a package crate whose version in
//! `Cargo.toml` isn't the one in `package.haus`, or whose `links` isn't its
//! library's name.
//!
//! A codec applies inside packages' types too (spec §13.4): the packages'
//! types that contain its type, directly or not, are generated again in the
//! application's output, one module per package (`acme_orders`), with the
//! codec applied; their other types stay their crates'. For that, a package
//! crate passes on the packages its schema reaches (`haus_graph`) and
//! re-exports their crates, so a crate sees its dependencies' packages
//! without depending on them.
//!
//! A codec runs also when a value is decoded as its type: an application's
//! own type with a codec is generated as the codec's host type (`pub type
//! Money = haus::Coded<crate::Cents>`), and the type without the codec, the
//! codec's `Base`, as `MoneyBase`. One codec per id: two for one id fail the
//! build as a mistake of its configuration, an error without a code.
//!
//! Imports are loaded and checked by haus-fmt-schema (spec §13.3); files
//! the schema imports (`import ./common (Address)`) are generated into the
//! same output, as modules ([`Config::compile`]). The build's root, which
//! relative imports stay inside, is by default the crate's directory
//! (`CARGO_MANIFEST_DIR`), not the schema's own directory: a crate's schemas
//! share files across its folders, not with other crates ([`Config::root`]).

mod codegen;
mod graph;
pub mod roc;

// The schema syntax tree and schema packages are haus-fmt-schema's, which
// also loads and checks schemas with their imports.
use haus_schema::{Schema, packages, syntax as schema};

use codegen::Imported;
use graph::{Place, Unit};
use haus::ErrorCode as Code;
use packages::{MANIFEST, Manifest};
use proc_macro2::TokenStream;
use quote::{format_ident, quote};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::{env, fs};

pub use codegen::Codec;
/// What went wrong, and where: `src/order.schema.haus:3:5: unknown type Strin`.
pub use haus_schema::Error;
/// Something a schema allows but probably doesn't mean, with where it is:
/// `3:1: unknown attribute @since: this version of haus ignores it`. Build
/// scripts report warnings to Cargo.
pub use haus_schema::Warning;
pub use haus_schema::{Explicit, Locator, Options, Packages};

type Result<T, E = Error> = std::result::Result<T, E>;

/// How to generate code for a schema.
#[derive(Debug, Clone, Default)]
pub struct Config {
    codecs: Vec<Codec>,
    /// Codecs by a type's name in the schema compiled ([`Config::codec_for`]).
    named: Vec<(String, String)>,
    quiet: bool,
    without_attributes: bool,
    /// The build's root, relative to the crate's directory ([`Config::root`]).
    root: Option<PathBuf>,
}

impl Config {
    pub fn new() -> Config {
        Config::default()
    }

    /// Use the codec at `path` (a type implementing `haus::Codec`) for the type
    /// with this id: `.codec("std/time#Date", "crate::codecs::JiffDate")`.
    /// A codec chooses the type's Rust type; it runs after the type's
    /// schema is checked, its rule included, whatever the codec
    /// (packages.md §7), and carries no rule of its own.
    pub fn codec(mut self, id: impl Into<String>, path: impl Into<String>) -> Config {
        self.codecs.push(Codec { id: id.into(), path: path.into() });
        self
    }

    /// Use the codec at `path` for the type called `name` in the schema
    /// compiled (one it defines or imports), whatever its id: for the types
    /// of your own files, `.codec_for("Money", "crate::Cents")` rather than
    /// `.codec("./src/shared/money#Money", …)`. A name the schema doesn't
    /// have fails the build, as a mistake of its configuration (an error
    /// without a code).
    pub fn codec_for(mut self, name: impl Into<String>, path: impl Into<String>) -> Config {
        self.named.push((name.into(), path.into()));
        self
    }

    /// The codecs for `schema`: those given by id, and those given by a type's name, with its id.
    fn codecs_of(&self, schema: &Schema) -> Result<Vec<Codec>> {
        let named = self.named.iter().map(|(name, path)| match schema.definition(name) {
            Some(d) => Ok(Codec { id: d.id.to_string(), path: path.clone() }),
            // A mistake of the build's configuration, as two codecs for one id.
            None => Err(Error::config(format!(
                "codec_for({name:?}): the schema has no type {name} (it neither defines nor imports one)"
            ))),
        });
        self.codecs.iter().cloned().map(Ok).chain(named).collect()
    }

    /// The build's root (spec §13.3, "The root"), relative to the crate's
    /// directory: a directory that contains the schemas compiled, resolved
    /// to its real path once. Their relative imports never go above it
    /// (`import-outside-root`) and follow no symbolic link
    /// (`import-not-found`). By default the crate's directory
    /// (`CARGO_MANIFEST_DIR`), for a schema inside it (a schema elsewhere:
    /// its own real directory), so that a crate's schemas share files across
    /// its folders but not with other crates; to share files with a sibling
    /// crate, give the directory above both: `.root("..")`.
    pub fn root(mut self, dir: impl Into<PathBuf>) -> Config {
        self.root = Some(dir.into());
        self
    }

    /// Don't report the schema's warnings ([`Warning`]) to Cargo.
    pub fn quiet(mut self) -> Config {
        self.quiet = true;
        self
    }

    /// Leave the schema's attributes out, as if they weren't written: the
    /// code decodes and encodes the same (spec §15), without `#[deprecated]`.
    /// For tests of that.
    #[doc(hidden)]
    pub fn without_attributes(mut self) -> Config {
        self.without_attributes = true;
        self
    }

    /// Generate `$OUT_DIR/<name>.rs` for `<name>.schema.haus`; include it with
    /// `haus::include_schema!("<name>")`.
    ///
    /// The files the schema imports (`import ./common (Address)`) are
    /// generated into the same file, each as a module named after its path
    /// from the schema's directory: `common`, `billing_common` for
    /// `billing/common.schema.haus`, `up_shared_money` for
    /// `../shared/money.schema.haus`.
    pub fn compile(&self, schema: impl AsRef<Path>) -> Result<()> {
        let schema = schema.as_ref();
        self.compile_as(schema, &stem(schema))
    }

    /// Like [`Config::compile`], to `$OUT_DIR/<name>.rs`: to compile one schema
    /// with different codecs.
    pub fn compile_as(&self, schema: impl AsRef<Path>, name: &str) -> Result<()> {
        let schema = schema.as_ref();
        let crate_dir = PathBuf::from(var("CARGO_MANIFEST_DIR")?);
        let path = crate_dir.join(schema).canonicalize().map_err(|e| Error::at(schema, Code::ImportNotFound, e))?;
        let crate_dir = crate_dir.canonicalize().unwrap_or(crate_dir);
        let packages = Packages::from_env()?;
        // The ids of the crate's files are their paths from the build's root, as in every
        // binding (spec §13.3, "Identity"): `./src/order#Order` with the crate's directory as the root.
        let root = match &self.root {
            Some(root) => Some(crate_dir.join(root)),
            None => path.starts_with(&crate_dir).then(|| crate_dir.clone()),
        };
        let options = Options { packages: &packages, root: root.as_deref(), ..Options::default() };
        self.emit(&path, &options, &packages, name, "")?;
        Ok(())
    }

    /// For a schema package crate: generate the types of its `schema.haus`
    /// to `$OUT_DIR/schema.rs` (`haus::include_schema!("schema")`), with ids
    /// from its manifest, and tell dependent crates where it is.
    ///
    /// Checks the crate too: its version is the manifest's, and its `links`
    /// is its library name, which generated code names it by. An error of
    /// these has no code: it is a mistake in the crate, not in a schema.
    pub fn package(&self) -> Result<()> {
        let dir = PathBuf::from(var("CARGO_MANIFEST_DIR")?);
        let manifest = Manifest::read(&dir)?;
        let version = var("CARGO_PKG_VERSION")?;
        if version != manifest.version {
            return Err(Error::config(format!(
                "the package.haus of {} says version {}, its Cargo.toml {version}: release both with the same version, \
                 by changing one of them",
                manifest.name, manifest.version
            )));
        }
        let lib = crate_lib(&dir)?;
        let schema_path = manifest.schema_path(&dir)?;
        let packages = Packages::from_env()?;
        let options = Options { packages: &packages, ..Options::default() };
        let schema = self.emit(&schema_path, &options, &packages, "schema", &deps_module(&packages))?;
        // The packages its schema reaches, for the crates that depend on this one.
        let graph = PathBuf::from(var("OUT_DIR")?).join(packages::GRAPH);
        let used = schema.packages().iter().map(|p| p.name.as_str()).filter(|name| *name != manifest.name);
        fs::write(&graph, packages.graph(used)?).map_err(|e| Error::at(&graph, Code::ImportNotFound, e))?;
        rerun_if_changed(&dir.join(MANIFEST));
        rerun_if_changed(&dir.join("Cargo.toml"));
        println!("cargo::metadata=haus_package={}", dir.display());
        // The name code uses for this crate: its `links`, which is its library name.
        println!("cargo::metadata=haus_crate={lib}");
        println!("cargo::metadata=haus_graph={}", graph.display());
        Ok(())
    }

    /// The Rust code for the schema file at `path`, loaded with `options`
    /// (its packages found by `options.packages`), the types of the package
    /// `@org/name` being in the crate `krate(name)`. Build scripts use
    /// [`Config::compile`]; this is for tests and tools.
    #[doc(hidden)]
    pub fn generate(&self, path: &Path, options: &Options, krate: &dyn Fn(&str) -> String) -> Result<String> {
        self.load(path, options, krate).map(|(_, code)| code)
    }

    /// The schema at `path`, and its code.
    fn load(&self, path: &Path, options: &Options, krate: &dyn Fn(&str) -> String) -> Result<(Schema, String)> {
        let schema = Schema::load_with(path, &Options { without_attributes: self.without_attributes, ..*options })?;
        let codecs = self.codecs_of(&schema)?;
        let code = code_of(&schema, self.without_attributes, &codecs, krate)?;
        Ok((schema, code))
    }

    /// Writes the code for the schema at `path`, then `more`, to `$OUT_DIR/<name>.rs`.
    fn emit(&self, path: &Path, options: &Options, packages: &Packages, name: &str, more: &str) -> Result<Schema> {
        rerun_if_changed(path);
        // haus-fmt-schema never prints: the build script tells Cargo what it read.
        packages.files().iter().for_each(|f| rerun_if_changed(f));
        let krate = |package: &str| packages.find(package).map(|p| p.krate.clone()).unwrap_or_default();
        let (schema, code) = self.load(path, options, &krate)?;
        schema.files().iter().filter_map(|f| f.path.as_deref()).for_each(rerun_if_changed);
        if !self.quiet {
            warnings(&schema, None).iter().for_each(|w| println!("cargo::warning={w}"));
        }
        let out = PathBuf::from(var("OUT_DIR")?).join(format!("{name}.rs"));
        fs::write(&out, code + more).map_err(|e| Error::at(&out, Code::ImportNotFound, e))?;
        Ok(schema)
    }
}

/// The warnings about the files that code is generated for, the root and the
/// application's files, each with its file's path; the root's is `root` if given.
fn warnings(schema: &Schema, root: Option<&Path>) -> Vec<String> {
    let files = schema.files().iter().enumerate().filter(|(i, f)| *i == 0 || (f.package.is_none() && !f.is_standard()));
    let mut all: Vec<String> = files
        .flat_map(|(i, f)| {
            let path = root.filter(|_| i == 0).or(f.path.as_deref());
            let path = path.map(|p| p.display().to_string()).unwrap_or_default();
            f.warnings().iter().map(move |w| format!("{path}:{w}"))
        })
        .collect();
    if schema.warnings_left_out() > 0 {
        all.push(format!("{} more warnings are not shown", schema.warnings_left_out()));
    }
    all
}

/// For a package crate: a module that re-exports the crates of the schema
/// packages it depends on (`pub use ::haus_money;`), through which crates
/// that depend on it name their types (the codec closure, spec §13.4).
fn deps_module(packages: &Packages) -> String {
    let mut crates: Vec<&str> = packages.iter().filter(|p| p.through.is_none()).map(|p| p.krate.as_str()).collect();
    crates.sort();
    crates.dedup();
    if crates.is_empty() {
        return String::new();
    }
    let uses: String = crates.iter().map(|c| format!("    pub use ::{c};\n")).collect();
    format!(
        "\n/// The crates of the schema packages this one depends on, for the code that\n\
         /// haus-fmt-build generates in crates that depend on this one.\n\
         #[doc(hidden)]\npub mod {} {{\n{uses}}}\n",
        packages::DEPS_MODULE
    )
}

/// [`Config::package`] with no codecs: the whole build script of a schema package.
pub fn package() -> Result<()> {
    Config::new().package()
}

/// Check a schema on its own, without the files and packages it imports
/// (spec §14). Returns its warnings. One that imports nothing but standard
/// modules is checked as a whole; of another, its syntax and what the file
/// says by itself: what its names stand for is known only with its imports.
pub fn check(text: &str) -> Result<Vec<Warning>> {
    let file = schema::parse(text)?;
    if file.imports.iter().all(|i| i.module.starts_with("std/")) {
        return Ok(Schema::parse(text)?.warnings().to_vec());
    }
    let at = |(pos, code, reason)| Error::from(schema::error(text, pos, code, reason));
    Ok(file.warnings.into_iter().map(at).collect())
}

/// The Rust code for a schema given as text, with the id `id`, without
/// touching the environment. It imports std modules and `packages`, not
/// files.
pub fn generate(text: &str, id: &str, codecs: &[Codec], packages: &Packages) -> Result<String> {
    let options = Options { packages, id: Some(id), ..Options::default() };
    let schema = Schema::parse_with(text, &options)?;
    let krate = |package: &str| packages.find(package).map(|p| p.krate.clone()).unwrap_or_default();
    code_of(&schema, false, codecs, &krate)
}

/// The checks of the rules of the schema given as text, with the id `id`
/// (it imports nothing): its module `__haus_rules`, without its types.
/// haus-fmt's std/time, whose types are built in, checks its rules with the
/// one this generates from `spec/std/time.schema.haus`.
#[doc(hidden)]
pub fn rules_module(text: &str, id: &str) -> Result<String> {
    let schema = Schema::parse_with(text, &Options { id: Some(id), ..Options::default() })?;
    let Some(compiled) = schema.files()[0].rules() else { return codegen::print(quote! {}, id) };
    let ids: Vec<String> = compiled.types.iter().map(|(name, _)| format!("{id}#{name}")).collect();
    let own: Vec<(&str, &str, u32)> =
        compiled.types.iter().zip(&ids).map(|((name, index), id)| (&**name, id.as_str(), *index)).collect();
    codegen::print(codegen::rule_checks(&compiled.program.to_bytes(), &own), id)
}

fn codec_ids(codecs: &[Codec]) -> Vec<&str> {
    codecs.iter().map(|c| c.id.as_str()).collect()
}

/// The stack that code is generated on. A type nests at most 128 levels
/// deep (spec §14), but reading and printing the code of one takes several
/// calls a level, in `syn` too: more than the main thread of a build script
/// has on Windows (1 MiB), or a test's (2 MiB).
const STACK: usize = 64 << 20;

/// Runs `make` on a stack of [`STACK`] bytes, whatever the caller's has.
fn on_large_stack<T: Send>(make: impl FnOnce() -> Result<T> + Send) -> Result<T> {
    std::thread::scope(|scope| {
        let thread = std::thread::Builder::new().stack_size(STACK).spawn_scoped(scope, make);
        let thread = thread.map_err(|e| Error::config(format!("can't start a thread to generate code on: {e}")))?;
        thread.join().unwrap_or_else(|panic| std::panic::resume_unwind(panic))
    })
}

/// The code of a schema's files, the package `@org/name` being the crate `krate(name)`.
fn code_of(
    schema: &Schema,
    without_attributes: bool,
    codecs: &[Codec],
    krate: &dyn Fn(&str) -> String,
) -> Result<String> {
    let crates: HashMap<String, String> = schema.packages().iter().map(|p| (p.name.clone(), krate(&p.name))).collect();
    on_large_stack(|| {
        let units = graph::units(schema, without_attributes, &codec_ids(codecs), true, codegen::NAMING)?;
        generate_units(schema, &units, codecs, &|package| crates.get(package).cloned().unwrap_or_default())
    })
}

/// The code of a schema's files: the root's types, then a module for each
/// file it imports, and one for each package whose types are copied so
/// that the codecs apply inside them (the codec closure, spec §13.4).
fn generate_units(schema: &Schema, units: &[Unit], codecs: &[Codec], krate: &dyn Fn(&str) -> String) -> Result<String> {
    graph::check_codecs(units, codecs.iter().map(|c| c.id.as_str())).map_err(|e| in_root(e, units))?;
    let modules = graph::module_names(&units[1..], &[], "_", rust_module);
    let module = |u: usize| format_ident!("{}", modules[u - 1]);
    // The types with a rule in the rule language (spec/rules.md), by file:
    // an application file's are checked by its module's `__haus_rules`, a
    // package's by its crate's.
    let unit_of: HashMap<usize, usize> =
        units.iter().enumerate().filter(|(_, unit)| unit.package.is_none()).map(|(u, unit)| (unit.index, u)).collect();
    let ruled: Vec<(usize, &str, String, u32)> = schema
        .files()
        .iter()
        .enumerate()
        .filter_map(|(i, f)| Some((i, f.id.as_deref().unwrap_or_default(), f.rules()?)))
        .flat_map(|(i, id, compiled)| {
            compiled.types.iter().map(move |(name, index)| (i, &**name, format!("{id}#{name}"), *index))
        })
        .collect();
    // The path of a type's rule from the module of unit `u`.
    let rule_path = |u: usize, file: usize, name: &str| -> Option<String> {
        match (unit_of.get(&file), &schema.files()[file].package) {
            (Some(&v), _) => Some(format!("{}::__haus_rules::{name}", unit_path(&modules, u, v))),
            (None, Some(package)) => Some(format!("::{}::__haus_rules::{name}", krate(package))),
            (None, None) => None,
        }
    };
    let items = units
        .iter()
        .enumerate()
        .map(|(u, unit)| {
            let imports = unit
                .imports
                .iter()
                .map(|(key, origin)| {
                    let name = graph::type_name(key);
                    let path = match &origin.place {
                        Place::Std(module) => format!("::haus::{module}::{name}"),
                        Place::Package(package) => format!("::{}::{name}", krate(package)),
                        // A type of its own that a copied member names.
                        Place::Unit(to) if *to == u => name.to_owned(),
                        Place::Unit(to) => format!("{}::{name}", unit_path(&modules, u, *to)),
                    };
                    // The application's copy of a package's type (the codec closure).
                    let copy = matches!(origin.place, Place::Unit(to) if units[to].package.is_some());
                    let within = origin.inline.as_ref().filter(|_| origin.place == Place::Unit(u));
                    let imported = Imported {
                        id: origin.id.clone(),
                        path,
                        params: origin.params,
                        shape: origin.shape.clone(),
                        copy,
                        nominal: origin.nominal,
                        secret: origin.secret,
                        inline: origin.inline.as_ref().map(|i| i.shown.clone()),
                        within: within.map(|i| i.within.clone()),
                    };
                    (key.clone(), imported)
                })
                .collect::<HashMap<_, _>>();
            // The checks of the rules of every type with one, by id.
            let rules: Vec<Codec> = ruled
                .iter()
                .filter_map(|(file, name, id, _)| Some(Codec { id: id.clone(), path: rule_path(u, *file, name)? }))
                .collect();
            let input = codegen::Input {
                text: &unit.text,
                id: &unit.id,
                imports: &imports,
                own: &unit.own,
                codecs,
                rules: &rules,
                check_codecs: u == 0,
                copy: unit.package.is_some(),
            };
            let items = codegen::generate(&unit.file, &input).map_err(|e| {
                let e = Error::from(e);
                match &unit.path {
                    Some(path) => e.in_file(path),
                    None => e,
                }
            })?;
            // A file's rules, carried by its module (a copy of a package's types uses its crate's).
            let file = &schema.files()[unit.index];
            let own: Vec<(&str, &str, u32)> = ruled
                .iter()
                .filter(|(i, ..)| *i == unit.index && unit.package.is_none())
                .map(|(_, name, id, index)| (*name, id.as_str(), *index))
                .collect();
            let items = match (file.rules(), own.is_empty()) {
                (Some(compiled), false) => {
                    let checks = codegen::rule_checks(&compiled.program.to_bytes(), &own);
                    quote! { #items #checks }
                }
                _ => items,
            };
            Ok(match u {
                0 => items,
                _ => {
                    let (name, file) = (module(u), unit.path.as_deref().and_then(Path::file_name));
                    let doc = match &unit.package {
                        Some(package) => format!(
                            " The types of `{}` that contain a codec's type, so that the codec applies inside \
                             them (spec §13.4). The package's other types are `{}`'s.",
                            unit.id,
                            krate(package)
                        ),
                        None => format!(
                            " The types of `{}` ({}).",
                            unit.id,
                            file.map(|f| f.to_string_lossy()).unwrap_or_default()
                        ),
                    };
                    quote! {
                        #[doc = #doc]
                        pub mod #name { #items }
                    }
                }
            })
        })
        .collect::<Result<Vec<TokenStream>>>()?;
    codegen::print(quote! { #(#items)* }, &units[0].id)
}

/// The path of the module of the unit `to` from that of the unit `from`:
/// the root's types stand beside the modules of the others.
fn unit_path(modules: &[String], from: usize, to: usize) -> String {
    match (from, to) {
        _ if from == to => "self".to_owned(),
        (_, 0) => "super".to_owned(),
        (0, _) => format!("self::{}", modules[to - 1]),
        _ => format!("super::{}", modules[to - 1]),
    }
}

/// Keys of one record that become the same field name in `language`, with
/// each key's name from `name`: where to report it (the second of them) and
/// the message, which names the record (`place`), all those keys in schema
/// order, and the name. The first such name in schema order, so the error is
/// the same however often the schema is generated.
fn field_clash(
    fields: &[schema::Field],
    name: impl Fn(&str) -> String,
    place: &str,
    language: &str,
) -> Option<(usize, String)> {
    let names: Vec<String> = fields.iter().map(|f| name(&f.key)).collect();
    let mut counts: HashMap<&str, usize> = HashMap::new();
    names.iter().for_each(|n| *counts.entry(n.as_str()).or_default() += 1);
    let first = names.iter().find(|n| counts[n.as_str()] > 1)?;
    let keys: Vec<(String, usize)> =
        fields.iter().zip(&names).filter(|(_, n)| *n == first).map(|(f, _)| (format!("{:?}", f.key), f.pos)).collect();
    let listed = match keys.split_last() {
        Some((last, [one])) => format!("{} and {} both", one.0, last.0),
        Some((last, rest)) => {
            format!("{} and {} all", rest.iter().map(|k| k.0.as_str()).collect::<Vec<_>>().join(", "), last.0)
        }
        None => return None,
    };
    Some((keys[1].1, format!("in {place}, the keys {listed} become the {language} field `{first}`")))
}

/// An error about the schema as a whole, in its root file.
fn in_root(e: Error, units: &[Unit]) -> Error {
    match units[0].path.as_deref() {
        Some(path) if e.path().is_none() => e.in_file(path),
        _ => e,
    }
}

/// The module of an imported file in Rust: `billing_common` for `billing/common`.
fn rust_module(segments: &[String]) -> String {
    let words: Vec<String> = segments
        .iter()
        .flat_map(|s| s.split(|c: char| !c.is_ascii_alphanumeric()))
        .filter(|w| !w.is_empty())
        .map(|w| w.to_ascii_lowercase())
        .collect();
    let name = words.join("_");
    match name.as_str() {
        "" => "file".into(),
        n if n.starts_with(|c: char| c.is_ascii_digit()) => format!("file_{n}"),
        n if syn::parse_str::<syn::Ident>(n).is_err() => format!("{n}_"),
        _ => name,
    }
}

/// The library name of the package crate in `dir`, checked: generated code
/// names the crate by its `links` (Cargo passes the package's metadata only
/// with one), so `links` must be its library name (G9).
fn crate_lib(dir: &Path) -> Result<String> {
    let path = dir.join("Cargo.toml");
    let package = var("CARGO_PKG_NAME")?;
    let toml = fs::read_to_string(&path).map_err(|e| Error::at(&path, Code::ImportNotFound, e))?;
    let lib = lib_name(&toml).unwrap_or_else(|| package.replace('-', "_"));
    match env::var("CARGO_MANIFEST_LINKS") {
        Ok(links) if links == lib => Ok(lib),
        Ok(links) => Err(Error::config(format!(
            "the Cargo.toml of {package} has links = \"{links}\", but its library is {lib}: crates that use its types \
             name it by its links, so they must be the same: links = \"{lib}\""
        ))),
        Err(_) => Err(Error::config(format!(
            "the Cargo.toml of {package} has no links: add links = \"{lib}\" (its library name) to [package], so that \
             crates depending on it find its schema"
        ))),
    }
}

/// `name` in the `[lib]` table of a Cargo.toml, if it has one.
fn lib_name(toml: &str) -> Option<String> {
    let mut in_lib = false;
    for line in toml.lines().map(str::trim) {
        if line.starts_with('[') {
            in_lib = line.split('#').next().is_some_and(|t| t.trim() == "[lib]");
            continue;
        }
        let value = line.strip_prefix("name").map(str::trim_start).and_then(|r| r.strip_prefix('='));
        if let (true, Some(value)) = (in_lib, value) {
            let value = value.trim().strip_prefix('"')?;
            return value.split_once('"').map(|(name, _)| name.to_owned());
        }
    }
    None
}

/// Tells Cargo to rerun the build script when `path` changes (only in a build script).
fn rerun_if_changed(path: &Path) {
    if env::var_os("OUT_DIR").is_some() {
        println!("cargo::rerun-if-changed={}", path.display());
    }
}

fn var(key: &str) -> Result<String> {
    let reason = format!("{key} is not set: haus-fmt-build runs in a build script");
    env::var(key).map_err(|_| Error::new(Code::ImportUnavailable, reason))
}

/// `order` for `src/order.schema.haus`.
fn stem(path: &Path) -> String {
    let file = path.file_name().map(|f| f.to_string_lossy().into_owned()).unwrap_or_default();
    file.strip_suffix(".schema.haus").unwrap_or(&file).to_owned()
}
