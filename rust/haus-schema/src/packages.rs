//! Schema packages (spec §13.3): the manifest, what a package's files
//! follow, and the schema packages among a Cargo crate's direct dependencies.
//!
//! A package crate's build script calls `haus_build::package()`, which tells
//! Cargo where its manifest is (`cargo::metadata=haus_package=…`). Cargo
//! passes that only to crates that depend on it directly, as
//! `DEP_<LINKS>_HAUS_PACKAGE`: no registry, no network.
//!
//! A package crate also passes on the packages its schema reaches, directly
//! or not (`cargo::metadata=haus_graph=<file>`, [`GRAPH`]): the crates that
//! depend on it then see the packages their dependencies import, for
//! checking and for the codec closure (spec §13.4), and name their crates
//! through its re-exports ([`DEPS_MODULE`]). Only packages' files import
//! them: a crate's own files import its direct dependencies.

use crate::files::{self, FileCache, Kind};
use crate::locator::{Location, Locator};
use crate::{Error, Result, quote, shown, syntax, var};
use haus::ErrorCode;
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::{env, fs};

/// A schema package's manifest.
pub const MANIFEST: &str = "package.haus";
/// A schema package's one schema file, next to its manifest.
pub const SCHEMA: &str = "schema.haus";
/// The largest manifest, in bytes (64 KiB).
pub const MAX_MANIFEST: u64 = 64 * 1024;
/// The file in a package crate's `OUT_DIR` that lists the packages its
/// schema reaches, other than itself: `[{ name, dir, krate, version }]`,
/// `krate` being the path of the package's crate from this one
/// (`haus_money`, `haus_ledger::__haus_deps::haus_money`).
pub const GRAPH: &str = "haus_graph.haus";
/// The module of a package crate that re-exports the crates of the schema
/// packages it depends on, for the code generated in crates that depend on
/// it: `::haus_orders::__haus_deps::haus_money::Money`.
pub const DEPS_MODULE: &str = "__haus_deps";

/// The scope of the official packages, reserved for them (packages.md §3).
const OFFICIAL_SCOPE: &str = "@haus-fmt/";

/// The official packages (packages.md §3): name, manifest and schema, byte
/// for byte the files of `extensions/` (a test checks it). A crate whose
/// manifest takes one of these names must be byte for byte this package
/// (`duplicate-package`), and any other name in the scope `@haus-fmt/` is
/// no package's (`package-manifest`).
pub(crate) const OFFICIAL: [(&str, &str, &str); 3] = [
    ("@haus-fmt/money", include_str!("../official/money/package.haus"), include_str!("../official/money/schema.haus")),
    ("@haus-fmt/geo", include_str!("../official/geo/package.haus"), include_str!("../official/geo/schema.haus")),
    ("@haus-fmt/net", include_str!("../official/net/package.haus"), include_str!("../official/net/schema.haus")),
];

/// `package.haus`: `{ name: "@haus-fmt/money", version: "1.2.0" }`. Other
/// fields are ignored (packages.md §4), except `rules`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub name: String,
    pub version: String,
    /// Whether it has the field `rules` of packages.md 0.2, which makes the
    /// package `package-manifest` where a schema reaches it
    /// ([`Manifest::rules_field`]): its rules are written in its schema now.
    pub has_rules: bool,
}

impl Manifest {
    /// The manifest of the package in `dir`, checked (spec §13.3): a missing
    /// one is `import-not-found`, a symbolic link or a file that isn't a
    /// regular file `package-path` (not read), and one that isn't a valid
    /// manifest `package-manifest`.
    pub fn read(dir: &Path) -> Result<Manifest> {
        Manifest::read_as(dir, &files::shown_given(dir))
    }

    /// [`Manifest::read`], with the directory shown as `shown` in messages.
    pub(crate) fn read_as(dir: &Path, shown: &str) -> Result<Manifest> {
        let opened = files::open(&dir.join(MANIFEST), Kind::Manifest);
        files::manifest(shown, opened).map(|(manifest, _)| manifest)
    }

    /// The manifest written as `text`: one record, with a lowercase `name`
    /// `@org/name` and a semantic `version`. The error is the reason.
    pub fn parse(text: &str) -> Result<Manifest, String> {
        if text.len() as u64 > MAX_MANIFEST {
            return Err(format!("the manifest has {} bytes, more than 64 KiB", text.len()));
        }
        let values = haus::parse(text).map_err(|e| format!("the manifest is not valid haus: {e}"))?;
        let [record @ haus::Value::Record(_)] = values.as_slice() else {
            return Err("a manifest is one record: { name: \"@org/name\", version: \"1.0.0\" }".into());
        };
        let field = |key: &str| match record.get(key) {
            Some(haus::Value::String(s)) => Ok(s.to_string()),
            _ => Err(format!("the manifest needs a string field {key}")),
        };
        let has_rules = record.get("rules").is_some();
        let (name, version) = (field("name")?, field("version")?);
        if !is_package_name(&name) {
            return Err(format!(
                "\"{}\" is not a package name: @org/name in lowercase, each part starting with a letter or digit, \
                 made of a-z, 0-9, -, . and _, and not node_modules, at most {MAX_NAME} characters",
                quote(&name)
            ));
        }
        if name.starts_with(OFFICIAL_SCOPE) && !OFFICIAL.iter().any(|(official, ..)| *official == name) {
            let official: Vec<&str> = OFFICIAL.iter().map(|(official, ..)| *official).collect();
            return Err(format!(
                "\"{}\" is not a package name: the scope {OFFICIAL_SCOPE} is reserved for the official packages, \
                 built in ({})",
                quote(&name),
                official.join(", ")
            ));
        }
        if !is_semver(&version) {
            return Err(format!("\"{}\" is not a semantic version, like 1.2.0", quote(&version)));
        }
        Ok(Manifest { name, version, has_rules })
    }

    /// `package-manifest` for a manifest with the field `rules` of
    /// packages.md 0.2 (§4): rules are written in the package's
    /// `schema.haus` now (spec/rules.md), and a package that still lists
    /// them would otherwise load with its rules unchecked. The error is the
    /// reason; Ok for a manifest without the field.
    pub fn rules_field(&self) -> Result<(), String> {
        match self.has_rules {
            true => Err(format!(
                "the manifest of {} has the field rules of packages.md 0.2: rules are written in the package's \
                 schema.haus now, in the rule language (spec/rules.md); remove the field",
                quote(&self.name)
            )),
            false => Ok(()),
        }
    }

    /// The package's schema file, `schema.haus` in its directory `dir`
    /// (spec §13.3). Checked, not read: a missing file (or one its directory
    /// doesn't list with that spelling) is `import-not-found`, a symbolic
    /// link or a file that isn't a regular file `package-path`.
    pub fn schema_path(&self, dir: &Path) -> Result<PathBuf> {
        let path = dir.join(SCHEMA);
        let listed = files::listed(dir, SCHEMA.as_ref());
        match path.symlink_metadata() {
            Ok(meta) if listed && meta.is_file() => Ok(path),
            Ok(_) if listed => {
                let reason = format!(
                    "{}: its {SCHEMA} is a symbolic link or not a regular file; it is not read",
                    quote(&self.name)
                );
                Err(Error::new(ErrorCode::PackagePath, reason))
            }
            _ => {
                let reason =
                    format!("{} has no {SCHEMA} next to its manifest ({})", quote(&self.name), files::shown_given(dir));
                Err(Error::new(ErrorCode::ImportNotFound, reason))
            }
        }
    }

    pub fn major(&self) -> &str {
        self.version.split('.').next().unwrap_or_default()
    }

    /// `@haus-fmt/money@1`.
    pub fn id(&self) -> String {
        format!("{}@{}", self.name, self.major())
    }
}

/// The longest package name (npm's limit).
const MAX_NAME: usize = 214;

/// Whether `name` is `@org/name` (spec §13.3, `grammar.ebnf`), npm's rules
/// for scoped names in lowercase: each part starts with a lowercase letter
/// or digit, has only `a`–`z`, `0`–`9`, `-`, `.` and `_`, and is not
/// `node_modules`; the whole name has at most 214 characters.
pub fn is_package_name(name: &str) -> bool {
    let segment = |s: &str| {
        s.bytes().next().is_some_and(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
            && s.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"-._".contains(&b))
            && s != "node_modules"
    };
    name.len() <= MAX_NAME
        && name.strip_prefix('@').and_then(|n| n.split_once('/')).is_some_and(|(org, pkg)| segment(org) && segment(pkg))
}

/// Whether `version` is a semantic version (SemVer 2.0): `1.2.0`, `1.0.0-rc.1+build.5`.
pub(crate) fn is_semver(version: &str) -> bool {
    let number = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()) && (s == "0" || !s.starts_with('0'));
    let ident = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
    let (version, build) = version.split_once('+').map_or((version, None), |(v, b)| (v, Some(b)));
    let (core, pre) = version.split_once('-').map_or((version, None), |(v, p)| (v, Some(p)));
    let parts: Vec<&str> = core.split('.').collect();
    parts.len() == 3
        && parts.iter().all(|p| number(p))
        && pre.is_none_or(|p| p.split('.').all(|i| ident(i) && (!i.bytes().all(|b| b.is_ascii_digit()) || number(i))))
        && build.is_none_or(|b| b.split('.').all(ident))
}

/// A schema package among a crate's dependencies (Cargo, packages.md §3).
pub struct Crate {
    pub manifest: Manifest,
    /// Its directory, with the manifest.
    pub dir: PathBuf,
    /// The Rust crate with its types: `haus_money`.
    pub krate: String,
    /// The version its package manager gives it (Cargo's package version),
    /// if known: the manifest's must be the same (`package-version`).
    pub version: Option<String>,
    /// Its types and their number of parameters.
    pub types: HashMap<String, usize>,
    /// For a package that is not a dependency of this crate, but of a
    /// dependency's (from its [`GRAPH`]): that dependency's crate. Only
    /// packages' files import it; `krate` is a path through that crate.
    pub through: Option<String>,
}

/// The schema packages among a crate's direct dependencies, and those their
/// schemas reach: a [`Locator`] for build scripts. The direct ones count as
/// declared: Cargo lets a crate use only its direct dependencies. The others
/// only packages' files import (see [`Crate::through`]).
#[derive(Default)]
pub struct Packages {
    packages: Vec<Crate>,
    /// The [`GRAPH`]s they were read from.
    graphs: Vec<PathBuf>,
}

impl Packages {
    /// None: for schemas without package imports.
    pub fn none() -> Packages {
        Packages::default()
    }

    /// The direct dependencies that are schema packages, then the packages
    /// their schemas reach (each one's [`GRAPH`]) that aren't among them.
    pub fn from_env() -> Result<Packages> {
        let mut links: Vec<(String, String)> = env::vars()
            .filter_map(|(key, dir)| Some((key.strip_prefix("DEP_")?.strip_suffix("_HAUS_PACKAGE")?.to_owned(), dir)))
            .collect();
        links.sort();
        let direct = links
            .iter()
            .map(|(links, dir)| {
                let package = Crate::load(Path::new(dir), var(&format!("DEP_{links}_HAUS_CRATE"))?)?;
                // Set by haus-fmt-build 0.1.1 and later.
                Ok(Crate { version: env::var(format!("DEP_{links}_HAUS_VERSION")).ok(), ..package })
            })
            .collect::<Result<Vec<_>>>()?;
        let mut packages = Packages { packages: direct, graphs: vec![] };
        for (links, _) in &links {
            // Set by haus-fmt-build 0.1.1 and later, for the packages a schema reaches.
            let Ok(graph) = env::var(format!("DEP_{links}_HAUS_GRAPH")) else { continue };
            let through = var(&format!("DEP_{links}_HAUS_CRATE"))?;
            packages.graphs.push(PathBuf::from(&graph));
            for entry in read_graph(Path::new(&graph))? {
                if packages.packages.iter().any(|p| same_dir(&p.dir, Path::new(&entry.dir))) {
                    continue;
                }
                let krate = format!("{through}::{DEPS_MODULE}::{}", entry.krate);
                packages = packages.through(Path::new(&entry.dir), &krate)?;
                if let Some(p) = packages.packages.last_mut() {
                    p.version = entry.version;
                }
            }
        }
        Ok(packages)
    }

    /// With the package in `dir`, whose types are in the crate `krate`.
    pub fn with(mut self, dir: &Path, krate: &str) -> Result<Packages> {
        self.packages.push(Crate::load(dir, krate.to_owned())?);
        Ok(self)
    }

    /// With the package in `dir`, a dependency of a dependency, whose types
    /// are at the path `krate` through that dependency's crate:
    /// `haus_orders::__haus_deps::haus_money`. Only packages' files import it.
    pub fn through(mut self, dir: &Path, krate: &str) -> Result<Packages> {
        let via = krate.split("::").next().unwrap_or(krate).to_owned();
        self.packages.push(Crate { through: Some(via), ..Crate::load(dir, krate.to_owned())? });
        Ok(self)
    }

    /// The [`GRAPH`] of a package crate whose schema reached `used` (the
    /// names of the packages, itself left out), each with the path of its
    /// crate from this crate.
    pub fn graph<'a>(&self, used: impl IntoIterator<Item = &'a str>) -> Result<String> {
        let entries = used
            .into_iter()
            .map(|name| {
                let p = self.find(name)?;
                let version = p.version.clone().unwrap_or_else(|| p.manifest.version.clone());
                let dir = p.dir.to_str().ok_or_else(|| {
                    Error::at(&p.dir, ErrorCode::ImportNotFound, "the directory of a schema package must be UTF-8")
                })?;
                Ok(BTreeMap::from([
                    ("name".to_owned(), name.to_owned()),
                    ("dir".to_owned(), dir.to_owned()),
                    ("krate".to_owned(), p.krate.clone()),
                    ("version".to_owned(), version),
                ]))
            })
            .collect::<Result<Vec<_>>>()?;
        haus::to_string(&entries).map_err(|e| Error::new(ErrorCode::ImportNotFound, e.to_string()))
    }

    /// The one package called `name`.
    pub fn find(&self, name: &str) -> Result<&Crate> {
        match self.packages.iter().filter(|p| p.manifest.name == name).collect::<Vec<_>>().as_slice() {
            [one] => Ok(one),
            [] => Err(Error::new(
                ErrorCode::ImportNotFound,
                format!(
                    "package {name} not found among this crate's dependencies: \
                     add the crate that provides it (its build script calls haus_build::package)"
                ),
            )),
            [a, b, ..] => Err(Error::new(
                ErrorCode::DuplicatePackage,
                format!("two dependencies call themselves {name}: {} and {}", a.krate, b.krate),
            )),
        }
    }

    /// The packages.
    pub fn iter(&self) -> impl Iterator<Item = &Crate> {
        self.packages.iter()
    }

    /// The files read to find them: each package's manifest and schema
    /// file, and the dependencies' [`GRAPH`]s. A build script tells Cargo to
    /// rerun when one changes (haus-fmt-build does); this crate never prints.
    pub fn files(&self) -> Vec<PathBuf> {
        let own = self.packages.iter().flat_map(|p| [p.dir.join(MANIFEST), p.dir.join(SCHEMA)]);
        own.chain(self.graphs.iter().cloned()).collect()
    }
}

impl Locator for Packages {
    fn locate_in(&self, name: &str, from: Option<&Path>, _files: &mut FileCache) -> Result<Location> {
        let p = self.find(name)?;
        // A package's file: its imports were checked when its crate was built.
        let in_package = from.and_then(Path::parent).is_some_and(|d| self.packages.iter().any(|p| p.dir == d));
        match &p.through {
            Some(through) if !in_package => Err(Error::new(
                ErrorCode::UndeclaredPackage,
                format!(
                    "{name} is a dependency of {through}, not of this crate: add the crate that provides it to \
                     [dependencies] to import it"
                ),
            )),
            _ => Ok(Location { version: p.version.clone(), ..Location::new(&p.dir) }),
        }
    }
}

/// An entry of a [`GRAPH`].
struct Entry {
    dir: String,
    krate: String,
    version: Option<String>,
}

/// The entries of the [`GRAPH`] at `path`, which a dependency's build script wrote.
fn read_graph(path: &Path) -> Result<Vec<Entry>> {
    let text = fs::read_to_string(path).map_err(|e| Error::at(path, ErrorCode::ImportNotFound, e))?;
    let entries: Vec<BTreeMap<String, String>> =
        haus::from_str(&text).map_err(|e| Error::at(path, ErrorCode::ImportNotFound, e))?;
    entries
        .into_iter()
        .map(|mut e| {
            let mut take = |key: &str| e.remove(key);
            let (dir, krate, version) = (take("dir"), take("krate"), take("version"));
            match (dir, krate) {
                (Some(dir), Some(krate)) => Ok(Entry { dir, krate, version }),
                _ => Err(Error::at(path, ErrorCode::ImportNotFound, "an entry without its dir or krate")),
            }
        })
        .collect()
}

/// Whether `a` and `b` are the same directory.
fn same_dir(a: &Path, b: &Path) -> bool {
    a == b || b.canonicalize().is_ok_and(|b| a == b)
}

impl Crate {
    fn load(dir: &Path, krate: String) -> Result<Crate> {
        let dir = &dir.canonicalize().map_err(|e| Error::at(&files::given(dir), ErrorCode::ImportNotFound, e))?;
        let named = files::given(dir);
        let mut files = FileCache::of_package(dir);
        let (manifest, manifest_text) = files.manifest(dir)?;
        let path = dir.join(SCHEMA);
        let text = files.schema(&path, Kind::PackageSchema, || {
            format!("{} has no {SCHEMA} next to its manifest ({})", manifest.name, shown(&named))
        })?;
        official_copy(&manifest.name, &manifest_text, &text, &krate)?;
        // Its own types are all that is read here: spreads of imported types are left in place.
        let file =
            syntax::parse_with_imported_spreads(&text).map_err(|e| Error::from(e).in_file(&named.join(SCHEMA)))?;
        imports_no_files(&manifest, &file, &text).map_err(|e| e.in_file(&named.join(SCHEMA)))?;
        let types = file.types.into_iter().map(|t| (t.name, t.params.len())).collect();
        Ok(Crate { manifest, dir: dir.to_owned(), krate, version: None, types, through: None })
    }
}

/// An official package can't be replaced (packages.md §3): a crate whose
/// manifest takes an official package's name must have its files byte for
/// byte, else `duplicate-package`. Other names pass.
fn official_copy(name: &str, manifest: &str, schema: &str, krate: &str) -> Result<()> {
    match OFFICIAL.iter().find(|(official, ..)| *official == name) {
        Some((_, m, s)) if (*m, *s) != (manifest, schema) => {
            let reason = format!(
                "{name} is an official package, built in, and the crate {krate} has a copy of it that differs \
                 (its package.haus or schema.haus): an official package can't be replaced; depend on the \
                 official crate of this haus-fmt-schema release"
            );
            Err(Error::new(ErrorCode::DuplicatePackage, reason))
        }
        _ => Ok(()),
    }
}

/// A package's schema (`text`, parsed as `file`) imports standard modules and
/// packages, never files (spec §13.3): a relative import is `package-path`.
pub fn imports_no_files(manifest: &Manifest, file: &syntax::File, text: &str) -> Result<()> {
    match file.imports.iter().find(|imp| imp.module.starts_with('.')) {
        Some(imp) => {
            let reason = format!(
                "can't import {}: the schema of {} can't import files, only packages by name",
                crate::quote(&imp.module),
                crate::quote(&manifest.name)
            );
            Err(syntax::error(text, imp.pos, ErrorCode::PackagePath, reason).into())
        }
        None => Ok(()),
    }
}

/// The manifest of the package whose schema is the file at `path`, with
/// the package's directory, if it is one (`schema.haus` next to a manifest).
pub fn package_of(path: &Path) -> Option<(&Path, Result<Manifest>)> {
    let dir = path.parent().filter(|_| files::is_package_schema(path))?;
    Some((dir, Manifest::read(dir)))
}

/// Whether the directory `dir` has a `package.haus`: one it lists with
/// that spelling (`Package.haus` makes no package, spec §13.3, "Spelling"),
/// whatever it is (a link or a directory is rejected when it is read).
pub fn has_manifest(dir: &Path) -> bool {
    dir.join(MANIFEST).symlink_metadata().is_ok() && files::listed(dir, MANIFEST.as_ref())
}

/// Whether the packages in `a` and `b` are copies of one package: their
/// manifests and schema files are the same, byte for byte (spec §13.3), and
/// regular files.
pub(crate) fn same_files(a: &Path, b: &Path) -> bool {
    let read = |dir: &Path| -> Option<Vec<std::rc::Rc<[u8]>>> {
        [(MANIFEST, Kind::Manifest), (SCHEMA, Kind::PackageSchema)]
            .iter()
            .map(|&(file, kind)| match files::open(&dir.join(file), kind) {
                files::Opened::Read(bytes) => Some(bytes),
                _ => None,
            })
            .collect()
    };
    read(a).is_some_and(|a| read(b) == Some(a))
}

#[cfg(test)]
mod tests {
    use super::{Crate, Manifest, OFFICIAL};
    use haus::ErrorCode;
    use std::fs;
    use std::path::Path;

    /// The built-in texts are the files of extensions/, byte for byte.
    #[test]
    fn the_official_packages_are_the_files_of_extensions() {
        let extensions = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../extensions");
        for ((name, manifest, schema), dir) in OFFICIAL.into_iter().zip(["money", "geo", "net"]) {
            let read = |file: &str| fs::read_to_string(extensions.join(dir).join(file)).unwrap();
            assert_eq!((manifest, schema), (read("package.haus").as_str(), read("schema.haus").as_str()), "{dir}");
            assert_eq!(Manifest::parse(manifest).unwrap().name, name);
        }
    }

    /// A package crate with `manifest` and `schema`, loaded as a dependency.
    fn load(manifest: &str, schema: &str) -> crate::Result<Crate> {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("package.haus"), manifest).unwrap();
        fs::write(dir.path().join("schema.haus"), schema).unwrap();
        Crate::load(dir.path(), "dep".into())
    }

    /// A crate whose manifest says @haus-fmt/money must be the official
    /// package byte for byte (packages.md §3, packages.official.not-replaced).
    #[test]
    fn an_official_package_is_byte_checked() {
        let (_, manifest, schema) = OFFICIAL[0];
        assert!(load(manifest, schema).is_ok());
        let changed = schema.replace("EUR", "XEU");
        assert_ne!(changed, schema, "the change changes the schema");
        let e = load(manifest, &changed).err().expect("a changed copy is refused");
        assert_eq!(e.code(), Some(ErrorCode::DuplicatePackage), "{e}");
        let e = load(&format!("{manifest}\n"), schema).err().expect("a changed manifest is refused");
        assert_eq!(e.code(), Some(ErrorCode::DuplicatePackage), "{e}");
    }

    /// Any other name in the scope @haus-fmt/ is no package's
    /// (packages.md §3, packages.official.scope-reserved).
    #[test]
    fn the_official_scope_is_reserved() {
        let e = load("{ name: \"@haus-fmt/uuid\", version: \"1.0.0\" }", "type Uuid = String").err().expect("refused");
        assert_eq!(e.code(), Some(ErrorCode::PackageManifest), "{e}");
        assert!(e.to_string().contains("@haus-fmt/uuid"), "{e}");
        assert!(Manifest::parse("{ name: \"@haus-fmt/money2\", version: \"1.0.0\" }").is_err());
        assert!(Manifest::parse("{ name: \"@haus-fmtx/money\", version: \"1.0.0\" }").is_ok());
    }
}
