//! Reading apart from compiling (packages.md §2, "Reading is separate from
//! compiling"; §3): a schema's files and the packages it is given are
//! values, read from the file system or made from data the program has from
//! anywhere, and a compile takes values only and reads no file.
//!
//! ```
//! use haus_schema::{Package, Schema, Sources};
//!
//! let codes = Package::make(
//!     r#"{ name: "@acme/codes", version: "1.0.0" }"#,
//!     "type Code = < >",
//! )?;
//! let sources = Sources::make("order.schema.haus", [
//!     ("order.schema.haus", "import @acme/codes@1 (Code)\nimport ./common (Id)\ntype Order = { id: Id, code: Code }"),
//!     ("common.schema.haus", "type Id = Int"),
//! ])?
//! .with_package(codes)?;
//! let schema = Schema::compile(&sources)?;
//! let order = haus::parse_one("{ id: 1, code: EUR }").unwrap();
//! assert!(schema.decode("Order", &order).is_ok());
//! # Ok::<(), haus_schema::Error>(())
//! ```

use crate::files::{self, FileCache, Kind};
use crate::locator::Explicit;
use crate::packages::{Manifest, SCHEMA};
use crate::resolve::{Options, Schema};
use crate::{Error, Result, quote, quote_module, shown, syntax};
use haus::ErrorCode as Code;
use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

/// A schema package as a value (packages.md §3): its manifest and its
/// schema text, its rules included, checked as a package read from a
/// directory is.
#[derive(Debug, Clone)]
pub struct Package {
    manifest: Manifest,
    pub(crate) text: Arc<PackageText>,
    /// Its directory's real path, if it was read from one.
    dir: Option<PathBuf>,
}

/// The texts of a package, as a compile takes them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PackageText {
    pub manifest: String,
    pub schema: String,
}

impl Package {
    /// A package made from plain data (packages.md §3): a manifest text and
    /// a schema text, checked as a package's files are, except for what
    /// concerns files: the manifest (`package-manifest`, at most 64 KiB) and
    /// the schema's size (`file-too-large`, at most 1 MiB). Its schema,
    /// its rules and imports, and a manifest's field `rules` of packages.md
    /// 0.2 (`package-manifest`) are checked when a schema that reaches it is
    /// compiled.
    pub fn make(manifest: &str, schema: &str) -> Result<Package> {
        let parsed = Manifest::parse(manifest).map_err(|reason| Error::new(Code::PackageManifest, reason))?;
        if schema.len() as u64 > files::MAX_FILE {
            let reason = format!("the schema of {} has {} bytes, more than 1 MiB", quote(&parsed.name), schema.len());
            return Err(Error::new(Code::FileTooLarge, reason));
        }
        let text = PackageText { manifest: manifest.to_owned(), schema: schema.to_owned() };
        Ok(Package { manifest: parsed, text: Arc::new(text), dir: None })
    }

    /// The package in the directory `dir`, read (packages.md §2): its
    /// `package.haus` and `schema.haus` as regular files, spelled exactly
    /// (`import-not-found`, `package-path`, `package-manifest`,
    /// `file-too-large`), the `version` of a `package.json` beside them
    /// (`package-version`, read leniently).
    pub fn read(dir: impl AsRef<Path>) -> Result<Package> {
        Package::read_through(dir.as_ref(), &mut FileCache::new())
    }

    /// [`Package::read`], its files read through `cache`.
    pub(crate) fn read_through(dir: &Path, cache: &mut FileCache) -> Result<Package> {
        let real = dir.canonicalize().map_err(|e| Error::at(&files::given(dir), Code::ImportNotFound, e))?;
        let shown_dir = files::shown_given(&real);
        cache.set_package(&real);
        let (manifest, manifest_text) = cache.manifest(&real)?;
        if let Some(version) = crate::locator::explicit_version(&real, cache)?
            && version != manifest.version
        {
            let reason = format!(
                "the package.haus of {} says version {}, its package.json {} ({})",
                quote(&manifest.name),
                quote(&manifest.version),
                quote(&version),
                shown_dir
            );
            return Err(Error::new(Code::PackageVersion, reason));
        }
        let path = real.join(SCHEMA);
        let schema = cache.schema(&path, Kind::PackageSchema, || {
            format!("{} has no {SCHEMA} next to its manifest ({shown_dir})", quote(&manifest.name))
        })?;
        let text = PackageText { manifest: manifest_text, schema: schema.to_string() };
        Ok(Package { manifest, text: Arc::new(text), dir: Some(real) })
    }

    /// Its manifest.
    pub fn manifest(&self) -> &Manifest {
        &self.manifest
    }

    /// Its name: `@acme/codes`.
    pub fn name(&self) -> &str {
        &self.manifest.name
    }

    /// Its directory, if it was read from one.
    pub fn dir(&self) -> Option<&Path> {
        self.dir.as_deref()
    }

    /// The directory it is known by in a compile: its real one, or a name
    /// of its own for one made from data.
    pub(crate) fn place(&self) -> PathBuf {
        self.dir.clone().unwrap_or_else(|| PathBuf::from(format!("<{}>", self.manifest.name)))
    }

    /// [`Package::place`], for a message.
    pub(crate) fn shown_place(&self) -> String {
        match &self.dir {
            Some(dir) => files::shown_given(dir),
            None => shown(&self.place()),
        }
    }

    /// Whether two packages are copies of one: the same manifest and schema
    /// texts, byte for byte (core §13.3).
    pub(crate) fn same_as(&self, other: &Package) -> bool {
        self.text.manifest == other.text.manifest && self.text.schema == other.text.schema
    }
}

/// The packages of the folder `folder` (packages.md §2): its
/// subdirectories that have a `package.haus`, each read as
/// [`Package::read`] reads it. One that can't be read, or whose
/// `package.json` gives another version, is left out, and named (by the
/// folder's last name and its own, `schemas/broken`) with why. More than a
/// build may read together is `too-many-files`.
pub fn read_folder(folder: impl AsRef<Path>) -> Result<Folder> {
    Explicit::new().folder(folder)?.read_values()
}

/// Packages read as values ([`read_folder`], [`Explicit::read_values`]).
#[derive(Debug, Clone)]
pub struct Folder {
    /// The packages read.
    pub packages: Vec<Package>,
    /// Those left out, each named (`schemas/broken`) with why.
    pub skipped: Vec<(String, Error)>,
}

/// The files of a schema (the entry file and the files its relative imports
/// reach, directly or not) and the packages given to it, as values: what
/// [`Schema::compile`] takes.
#[derive(Debug, Clone)]
pub struct Sources {
    /// The entry file's path: its real path, or a path under `/` for files made from data.
    pub(crate) entry: PathBuf,
    /// The build's root: relative imports stay inside it.
    pub(crate) root: PathBuf,
    pub(crate) files: BTreeMap<PathBuf, String>,
    pub(crate) packages: Explicit,
    /// The package whose `schema.haus` is the entry file, read with it (spec
    /// §13.3, packages.identity.entry-package): it imports no files.
    pub(crate) entry_package: Option<files::Found>,
}

impl Sources {
    /// Files made from data (packages.md §2): `files` by their paths,
    /// relative to the build's root and `/`-separated (`order.schema.haus`,
    /// `billing/common.schema.haus`), the entry file among them. Their
    /// relative imports resolve among them, staying inside the root.
    pub fn make<P: AsRef<str>, T: Into<String>>(
        entry: &str,
        files: impl IntoIterator<Item = (P, T)>,
    ) -> Result<Sources> {
        let root = PathBuf::from("/");
        let at = |p: &str| -> Result<PathBuf> {
            normal(&root, p).ok_or_else(|| {
                Error::new(Code::ImportOutsideRoot, format!("{} is not a path inside the root", quote(p)))
            })
        };
        let files = files
            .into_iter()
            .map(|(p, text)| {
                let text = text.into();
                match text.len() as u64 > files::MAX_FILE {
                    true => Err(Error::new(
                        Code::FileTooLarge,
                        format!("{} has {} bytes, more than 1 MiB", quote(p.as_ref()), text.len()),
                    )),
                    false => Ok((at(p.as_ref())?, text)),
                }
            })
            .collect::<Result<BTreeMap<_, _>>>()?;
        let entry = at(entry)?;
        if !files.contains_key(&entry) {
            return Err(Error::new(Code::ImportNotFound, format!("file not found: {}", shown(&entry))));
        }
        files::entry_names(&root, &entry)?;
        Ok(Sources { entry, root, files, packages: Explicit::new(), entry_package: None })
    }

    /// The schema file at `path` and the files its relative imports reach,
    /// read by the rules of core §13.3: inside the build's root (the
    /// directory of the file's real path), each name spelled as its
    /// directory lists it, no symbolic link followed, regular files within
    /// their limit, none in a package's directory. Packages it imports are
    /// not read here: give them with [`Sources::with_package`].
    pub fn read(path: impl AsRef<Path>) -> Result<Sources> {
        Sources::read_with_root(path, None)
    }

    /// [`Sources::read`], with the build's root `root` (core §13.3, "The
    /// root"), relative to the directory of the file's real path.
    pub fn read_with_root(path: impl AsRef<Path>, root: Option<&Path>) -> Result<Sources> {
        let path = path.as_ref();
        let mut cache = FileCache::new();
        // The root is checked against the entry file before the file is read (spec §13.3).
        let entry = files::root_path(path)?;
        let root = files::build_root(&entry, root)?;
        files::entry_names(&root, &entry)?;
        let text = files::read_root(path, &entry, &mut cache)?;
        cache.set_root(root.clone());
        // A package's schema.haus as the entry file is that package, its manifest read and checked: it imports no files.
        let entry_package =
            files::package_of(&entry, &mut cache).map_err(|e| e.in_file(&files::relative(&root, &entry)))?;
        let mut files = BTreeMap::from([(entry.clone(), text.to_string())]);
        let mut todo = if entry_package.is_some() { vec![] } else { vec![entry.clone()] };
        while let Some(from) = todo.pop() {
            let text = files[&from].clone();
            let place = files::relative(&root, &from);
            let file = syntax::parse(&text).map_err(|e| Error::from(e).in_file(&place))?;
            for import in file.imports.iter().filter(|i| i.module.starts_with("./") || i.module.starts_with("../")) {
                let at = |e: Error| {
                    let reason = format!("can't import {}: {}", quote_module(&import.module), e.reason());
                    let code = e.code().unwrap_or(Code::ImportNotFound);
                    Error::from(syntax::error(&text, import.pos, code, reason)).in_file(&place)
                };
                let source = files::file(&import.module, Some(&from), None, &mut cache).map_err(at)?;
                if files.contains_key(&source.path) {
                    continue;
                }
                if files.len() >= crate::resolve::MAX_FILES {
                    let reason = format!("more than {} schema files are imported", crate::resolve::MAX_FILES);
                    return Err(Error::new(Code::TooManyFiles, reason));
                }
                todo.push(source.path.clone());
                files.insert(source.path, source.text.to_string());
            }
        }
        Ok(Sources { entry, root, files, packages: Explicit::new(), entry_package })
    }

    /// The same sources, with the package `package` given to the build: two
    /// packages with one name are `duplicate-package`, unless they are copies.
    pub fn with_package(mut self, package: Package) -> Result<Sources> {
        self.packages = self.packages.value(package)?;
        Ok(self)
    }

    /// The same sources, with each of `packages`.
    pub fn with_packages(self, packages: impl IntoIterator<Item = Package>) -> Result<Sources> {
        packages.into_iter().try_fold(self, Sources::with_package)
    }

    /// The entry file's path.
    pub fn entry(&self) -> &Path {
        &self.entry
    }

    /// The files, by path, the entry file among them.
    pub fn files(&self) -> &BTreeMap<PathBuf, String> {
        &self.files
    }

    /// The text of the file a relative import `module` of the file at `from`
    /// names, compiled without reading files: resolved on the paths, inside
    /// the root (`import-outside-root`), or `import-not-found`.
    pub(crate) fn file(&self, module: &str, from: &Path) -> Result<(PathBuf, &str)> {
        let dir = from.parent().unwrap_or(&self.root);
        let path = normal(dir, &format!("{module}{}", files::EXTENSION))
            .filter(|p| p.starts_with(&self.root))
            .ok_or_else(|| {
                let reason = "its .. names go above the build's root; nothing there is looked at";
                Error::new(Code::ImportOutsideRoot, reason)
            })?;
        match self.files.get(&path) {
            Some(text) => Ok((path, text)),
            None => Err(Error::new(
                Code::ImportNotFound,
                format!("file not found: {}", shown(&files::relative(&self.root, &path))),
            )),
        }
    }
}

/// `relative` joined to `dir` without touching the file system: `.` names
/// left out, each `..` taking the name before it away; None if it goes above
/// the first name of `dir` or is absolute.
fn normal(dir: &Path, relative: &str) -> Option<PathBuf> {
    let mut out: Vec<Component> = dir.components().collect();
    let base = out.iter().take_while(|c| matches!(c, Component::RootDir | Component::Prefix(_))).count();
    for name in relative.split('/') {
        match name {
            "" | "." => {}
            ".." if out.len() > base => {
                out.pop();
            }
            ".." => return None,
            name if Path::new(name).components().count() == 1 => out.push(Component::Normal(name.as_ref())),
            _ => return None,
        }
    }
    Some(out.into_iter().collect())
}

impl Schema {
    /// Compile `sources` (packages.md §2): their entry file, the files it
    /// imports and the packages given, all values, reading no file. Every
    /// rule of core §13.3 and §14 is checked, the rules of every file and
    /// package it reaches are loaded (spec/rules.md §8), and each reached
    /// package's manifest has no field `rules` of packages.md 0.2.
    pub fn compile(sources: &Sources) -> Result<Schema> {
        Schema::compile_options(sources, &Options::default())
    }

    /// [`Schema::compile`], with `options` (`without_attributes`). Their
    /// packages, path and root are the sources': the ids of their files are
    /// their paths from the root (spec §13.3, "Identity").
    pub fn compile_options(sources: &Sources, options: &Options) -> Result<Schema> {
        let options =
            Options { packages: &sources.packages, path: Some(&sources.entry), root: Some(&sources.root), ..*options };
        Schema::compile_sources(sources, &options)
    }
}
