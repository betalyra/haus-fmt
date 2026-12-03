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
//! (`CARGO_MANIFEST_DIR`), for the Cargo ecosystem: a crate's schemas share
//! files across its folders, not with other crates ([`Config::root`]).

mod codegen;
mod graph;
pub mod roc;

// The schema syntax tree and schema packages are haus-fmt-schema's, which
// also loads and checks schemas with their imports.
use haus_schema::{Schema, packages, syntax as schema};

use codegen::Imported;
use graph::{Origin, Unit};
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
pub use haus_schema::{Explicit, Locator, Options, PackageRule, Packages};

type Result<T, E = Error> = std::result::Result<T, E>;

/// How to generate code for a schema.
#[derive(Debug, Clone, Default)]
pub struct Config {
    codecs: Vec<Codec>,
    /// The program's implementations of package rules ([`Config::with_rule`]).
    rules: Vec<Codec>,
    /// The packages taken shape-only ([`Config::shape_only`]).
    shape_only: Vec<String>,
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
    /// A codec chooses the type's Rust type; the type's package rule, if it
    /// has one, is checked before it, whatever the codec (packages.md §6).
    pub fn codec(mut self, id: impl Into<String>, path: impl Into<String>) -> Config {
        self.codecs.push(Codec { id: id.into(), path: path.into() });
        self
    }

    /// Use the implementation at `path` (a type implementing `haus::Rule`)
    /// of the package rule of the type with this id (packages.md §7,
    /// "Supplying a rule"): `.with_rule("@acme/ids@1#Id", "crate::rules::Ulid")`.
    /// A package crate names the implementations of its own rules this way,
    /// in its build script, and the crates that depend on it get them; an
    /// application supplies one for a package whose crate has none.
    pub fn with_rule(mut self, id: impl Into<String>, path: impl Into<String>) -> Config {
        self.rules.push(Codec { id: id.into(), path: path.into() });
        self
    }

    /// Take the package `name` (`@acme/ids`) shape-only (packages.md §7):
    /// the rules of its types are not checked, and not required. Reviewing
    /// the build script shows what goes unchecked.
    pub fn shape_only(mut self, name: impl Into<String>) -> Config {
        self.shape_only.push(name.into());
        self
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
        let krate = var("CARGO_PKG_NAME")?;
        // Files in this crate: `<crate>/<path>`; elsewhere: the schema's name (like the TypeScript binding).
        let crate_dir = crate_dir.canonicalize().unwrap_or(crate_dir);
        // Joined with `/` on every platform, as the ids of the files it imports are.
        let id = match path.strip_prefix(&crate_dir) {
            Ok(relative) => {
                let parts = relative.with_file_name(stem(&path));
                let parts: Vec<_> = parts.components().map(|c| c.as_os_str().to_string_lossy()).collect();
                format!("{krate}/{}", parts.join("/"))
            }
            Err(_) => stem(&path),
        };
        let packages = Packages::from_env()?;
        let root = match &self.root {
            Some(root) => Some(crate_dir.join(root)),
            None => path.starts_with(&crate_dir).then(|| crate_dir.clone()),
        };
        let rules = self.rule_paths(&packages);
        let (implemented, shape_only) = (implemented(&rules), self.shape_only_names());
        let options = Options {
            packages: &packages,
            id: Some(&id),
            project: Some((&krate, &crate_dir)),
            root: root.as_deref(),
            rules: &implemented,
            shape_only: &shape_only,
            rule_documents: false,
            ..Options::default()
        };
        self.emit(&path, &options, &packages, &rules, name, "")?;
        Ok(())
    }

    /// The implementations of package rules the generated code uses: those
    /// the crates of the packages carry (`::haus_money::iso::Iso`), then the
    /// program's own ([`Config::with_rule`]), which come first for an id.
    fn rule_paths(&self, packages: &Packages) -> Vec<Codec> {
        let carried = packages.iter().flat_map(|p| {
            p.rules.iter().map(|(id, path)| Codec { id: id.clone(), path: format!("::{}::{path}", p.krate) })
        });
        let own: Vec<Codec> = self.rules.clone();
        let carried: Vec<Codec> = carried.filter(|c| !own.iter().any(|o| o.id == c.id)).collect();
        own.into_iter().chain(carried).collect()
    }

    /// The packages taken shape-only, as names.
    fn shape_only_names(&self) -> Vec<&str> {
        self.shape_only.iter().map(String::as_str).collect()
    }

    /// For a schema package crate: generate the types of its `schema.haus`
    /// to `$OUT_DIR/schema.rs` (`haus::include_schema!("schema")`), with ids
    /// from its manifest, and tell dependent crates where it is.
    ///
    /// Checks the crate too: its version is the manifest's
    /// (`package-version`), and its `links` is its library name, which
    /// generated code names it by.
    pub fn package(&self) -> Result<()> {
        let dir = PathBuf::from(var("CARGO_MANIFEST_DIR")?);
        let manifest = Manifest::read(&dir)?;
        let version = var("CARGO_PKG_VERSION")?;
        if version != manifest.version {
            let reason = format!(
                "the package.haus of {} says version {}, its Cargo.toml {version} ({})",
                manifest.name,
                manifest.version,
                dir.display()
            );
            return Err(Error::at(&dir.join(MANIFEST), Code::PackageVersion, reason));
        }
        let lib = crate_lib(&dir)?;
        let schema_path = manifest.schema_path(&dir)?;
        let packages = Packages::from_env()?;
        let rules = self.rule_paths(&packages);
        let (implemented, shape_only) = (implemented(&rules), self.shape_only_names());
        // The crate's own rules: its generated code checks them, and it passes them on.
        let own: Vec<(&str, &str)> = self
            .rules
            .iter()
            .filter(|r| r.id.starts_with(&format!("{}#", manifest.id())))
            .map(|r| (r.id.as_str(), r.path.strip_prefix("crate::").unwrap_or(&r.path)))
            .collect();
        let options = Options {
            packages: &packages,
            rules: &implemented,
            shape_only: &shape_only,
            rule_documents: false,
            ..Options::default()
        };
        let schema = self.emit(&schema_path, &options, &packages, &rules, "schema", &deps_module(&packages))?;
        // The packages its schema reaches, for the crates that depend on this one.
        let graph = PathBuf::from(var("OUT_DIR")?).join(packages::GRAPH);
        let used = schema.packages().iter().map(|p| p.name.as_str()).filter(|name| *name != manifest.name);
        fs::write(&graph, packages.graph(used)?).map_err(|e| Error::at(&graph, Code::ImportNotFound, e))?;
        rerun_if_changed(&dir.join(MANIFEST));
        rerun_if_changed(&dir.join("Cargo.toml"));
        println!("cargo::metadata=haus_package={}", dir.display());
        // The name code uses for this crate: its `links`, which is its library name.
        println!("cargo::metadata=haus_crate={lib}");
        println!("cargo::metadata=haus_version={version}");
        println!("cargo::metadata=haus_graph={}", graph.display());
        println!("cargo::metadata=haus_rules={}", packages::rules_metadata(own));
        Ok(())
    }

    /// The Rust code for the schema file at `path`, loaded with `options`
    /// (its packages found by `options.packages`), the types of the package
    /// `@org/name` being in the crate `krate(name)`. Build scripts use
    /// [`Config::compile`]; this is for tests and tools.
    #[doc(hidden)]
    pub fn generate(&self, path: &Path, options: &Options, krate: &dyn Fn(&str) -> String) -> Result<String> {
        let rules = self.rules.clone();
        let implemented = implemented(&rules);
        let shape_only = self.shape_only_names();
        let rules_given = options.rules.is_empty() && options.shape_only.is_empty();
        let options = match rules_given {
            true => Options { rules: &implemented, shape_only: &shape_only, ..*options },
            false => *options,
        };
        self.load(path, &options, &rules, krate).map(|(_, code)| code)
    }

    /// The schema at `path`, and its code, the package rules at `rules`.
    fn load(
        &self,
        path: &Path,
        options: &Options,
        rules: &[Codec],
        krate: &dyn Fn(&str) -> String,
    ) -> Result<(Schema, String)> {
        let schema = Schema::load_with(path, &Options { without_attributes: self.without_attributes, ..*options })?;
        let units = graph::units_with(&schema, self.without_attributes, &codec_ids(&self.codecs), true)?;
        let code = generate_units(&schema, &units, &self.codecs, rules, krate)?;
        Ok((schema, code))
    }

    /// Writes the code for the schema at `path`, then `more`, to `$OUT_DIR/<name>.rs`.
    fn emit(
        &self,
        path: &Path,
        options: &Options,
        packages: &Packages,
        rules: &[Codec],
        name: &str,
        more: &str,
    ) -> Result<Schema> {
        rerun_if_changed(path);
        // haus-fmt-schema never prints: the build script tells Cargo what it read.
        packages.files().iter().for_each(|f| rerun_if_changed(f));
        let krate = |package: &str| packages.find(package).map(|p| p.krate.clone()).unwrap_or_default();
        let (schema, code) = self.load(path, options, rules, &krate)?;
        schema.files().iter().filter_map(|f| f.path.as_deref()).for_each(rerun_if_changed);
        if !self.quiet {
            // The files code is generated for: the root and the application's files.
            let files = schema.files().iter().enumerate().filter(|(i, f)| *i == 0 || f.package.is_none());
            for file in files.map(|(_, f)| f) {
                let path = file.path.as_deref().map(|p| p.display().to_string()).unwrap_or_default();
                file.warnings().iter().for_each(|w| println!("cargo::warning={path}:{w}"));
            }
        }
        let out = PathBuf::from(var("OUT_DIR")?).join(format!("{name}.rs"));
        fs::write(&out, code + more).map_err(|e| Error::at(&out, Code::ImportNotFound, e))?;
        Ok(schema)
    }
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

/// Check a schema on its own, without its imports (spec §14): its syntax and
/// the rules that need no other file. Returns its warnings.
pub fn check(text: &str) -> Result<Vec<Warning>> {
    Ok(schema::parse_with_imported_spreads(text)?.warnings.into_iter().map(Error::from).collect())
}

/// The Rust code for a schema given as text, with the id `id`, without
/// touching the environment. It imports std modules and `packages`, not
/// files; the rules their crates carry are applied, and required.
pub fn generate(text: &str, id: &str, codecs: &[Codec], packages: &Packages) -> Result<String> {
    let rules = Config::new().rule_paths(packages);
    let implemented = implemented(&rules);
    let options = Options { packages, id: Some(id), rules: &implemented, rule_documents: false, ..Options::default() };
    let schema = Schema::parse_with(text, &options)?;
    let units = graph::units_with(&schema, false, &codec_ids(codecs), true)?;
    let krate = |package: &str| packages.find(package).map(|p| p.krate.clone()).unwrap_or_default();
    generate_units(&schema, &units, codecs, &rules, &krate)
}

fn codec_ids(codecs: &[Codec]) -> Vec<&str> {
    codecs.iter().map(|c| c.id.as_str()).collect()
}

/// The package rules at `rules`, as haus-fmt-schema counts them: which type
/// ids have an implementation. The checks run in the generated code.
fn implemented(rules: &[Codec]) -> Vec<PackageRule> {
    rules.iter().map(|r| PackageRule { id: r.id.clone(), name: String::new(), check: |_| Ok(()) }).collect()
}

/// The code of a schema's files: the root's types, then a module for each
/// file it imports, and one for each package whose types are copied so
/// that the codecs apply inside them (the codec closure, spec §13.4).
fn generate_units(
    schema: &Schema,
    units: &[Unit],
    codecs: &[Codec],
    rules: &[Codec],
    krate: &dyn Fn(&str) -> String,
) -> Result<String> {
    graph::check_codecs(units, codecs.iter().map(|c| c.id.as_str())).map_err(|e| in_root(e, units))?;
    let modules = graph::module_names(&units[1..], &[], "_", rust_module);
    let module = |u: usize| format_ident!("{}", modules[u - 1]);
    // The types with a rule in the rule language (spec/rules.md), by file:
    // an application file's are checked by its module's `__haus_rules`, a
    // package's by its crate's.
    let unit_of: HashMap<usize, usize> =
        units.iter().enumerate().filter(|(_, unit)| unit.package.is_none()).map(|(u, unit)| (unit.index, u)).collect();
    let ruled: Vec<(usize, String, String, u32)> = schema
        .files()
        .iter()
        .enumerate()
        .filter_map(|(i, f)| Some((i, f, f.rules()?)))
        .flat_map(|(i, f, compiled)| {
            let id = f.id.clone().unwrap_or_default();
            compiled.types.iter().filter_map(move |(name, index)| {
                let ty_id = if id.is_empty() { name.clone() } else { format!("{id}#{name}") };
                Some((i, name.clone(), ty_id, (*index)?))
            })
        })
        .collect();
    // The path of a type's rule from the module of unit `u`.
    let rule_path = |u: usize, file: usize, name: &str| -> Option<String> {
        match (unit_of.get(&file), &schema.files()[file].package) {
            (Some(0), _) if u == 0 => Some(format!("self::__haus_rules::{name}")),
            (Some(0), _) => Some(format!("super::__haus_rules::{name}")),
            (Some(&v), _) if v == u => Some(format!("self::__haus_rules::{name}")),
            (Some(&v), _) => {
                let at = if u == 0 { "self" } else { "super" };
                Some(format!("{at}::{}::__haus_rules::{name}", modules[v - 1]))
            }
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
                    // The application's copy of a package's type (the codec closure).
                    let copy = matches!(origin, Origin::File { unit: to, .. } if units[*to].package.is_some());
                    let (path, params) = match origin {
                        Origin::Time => (format!("::haus::time::{name}"), 0),
                        Origin::Package { package, params, .. } => (format!("::{}::{name}", krate(package)), *params),
                        Origin::File { unit: 0, params, .. } => (format!("super::{name}"), *params),
                        Origin::File { unit: to, params, .. } => {
                            let at = if u == 0 { "self" } else { "super" };
                            (format!("{at}::{}::{name}", modules[to - 1]), *params)
                        }
                    };
                    let nominal = origin.nominal(schema);
                    (
                        key.clone(),
                        Imported { id: origin.id(key), path, params, shape: origin.shape(schema), copy, nominal },
                    )
                })
                .collect::<HashMap<_, _>>();
            let package_crate = unit.package.as_deref().map(krate);
            // The package rules, then the rule language's, which come first for an id.
            let lang: Vec<Codec> = ruled
                .iter()
                .filter_map(|(file, name, id, _)| Some(Codec { id: id.clone(), path: rule_path(u, *file, name)? }))
                .collect();
            let rules: Vec<Codec> = lang
                .iter()
                .cloned()
                .chain(rules.iter().filter(|r| !lang.iter().any(|l| l.id == r.id)).cloned())
                .collect();
            let input = codegen::Input {
                text: &unit.text,
                id: &unit.id,
                imports: &imports,
                codecs,
                rules: &rules,
                check_codecs: u == 0,
                copy: unit.package.is_some(),
                package_crate: package_crate.as_deref(),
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
                .map(|(_, name, id, index)| (name.as_str(), id.as_str(), *index))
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
        Ok(links) => Err(Error::at(
            &path,
            Code::ImportNotFound,
            format!(
                "{package} has links = \"{links}\", but its library is {lib}: crates that use its types name it by \
                 its links, so they must be the same: links = \"{lib}\""
            ),
        )),
        Err(_) => Err(Error::at(
            &path,
            Code::ImportNotFound,
            format!(
                "{package} has no links: add links = \"{lib}\" (its library name) to [package], so that crates \
                 depending on it find its schema"
            ),
        )),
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
