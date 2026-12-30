//! A schema file with its imports, loaded and compiled (spec §13.3, §14).
//!
//! The files are read first, each once: the root, and those its imports
//! reach. Then the schema is compiled from all of them together: their types
//! as they are written ([`Graph`]), the instances of these
//! ([`instances`](crate::instances)), and the rules of each file
//! ([`rulelang`](crate::rulelang)), every part paid from one load budget
//! ([`cost`](crate::cost)) before it is made.

use crate::cost::{Budget, Cost, STEPS};
use crate::files::{self, FileCache, Found, MAX_FILES, Together};
use crate::graph::{Graph, Notices, Source, Unresolved, Wrong};
use crate::instances::{self, Types};
use crate::locate::positions;
use crate::locator::{Locator, NoImports, duplicate};
use crate::rulelang::{Certificate, Compiled, Item, Loader as Rules, Steps, TypeItem, Use};
use crate::secrets::Secrets;
use crate::sources::Sources;
use crate::syntax::{self, STD_TIME};
use crate::types::{Deprecation, Instance, InstanceId, Names, Type, TypeId, Variant};
use crate::{Error, Result, Warning, quote, quote_module, shown};
use haus::ErrorCode as Code;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::{Arc, OnceLock};

/// The id of a schema given as text with no file name, as a file
/// `schema.schema.haus` at the root would have (spec §13.3,
/// packages.identity.text-schema).
pub const TEXT_SCHEMA_ID: &str = "./schema";

/// At most this many warnings are reported for one schema, all its files
/// together (spec §14, schema.warnings.cap): how many more there are is
/// [`Schema::warnings_left_out`].
pub const MAX_WARNINGS: usize = 200;

/// How to load a schema.
#[derive(Clone, Copy)]
pub struct Options<'a> {
    /// Finds the packages imports name (spec §13.3). [`NoImports`] (the
    /// default) finds none.
    pub packages: &'a dyn Locator,
    /// The root file's path: its relative imports resolve from it, and its
    /// own imports of packages are checked as its. None: a schema given as
    /// text, which imports no files.
    pub path: Option<&'a Path>,
    /// The id of a schema given as text (no `path`), for the ids of its
    /// types. Default `./schema` (spec §13.3, packages.identity.text-schema:
    /// `./schema#Order`). A standard module's own text given with its id
    /// (`std/uuid`) keeps it; any other id starts with `./`. Not used for a
    /// file loaded from a path, whose id is the same in every binding: `./`
    /// and its path from the build's root without `.schema.haus`
    /// (`./billing/order#Order`), or its package's (`@acme/orders@1#Order`).
    pub id: Option<&'a str>,
    /// The build's root (spec §13.3, "The root"): a directory that contains
    /// the root file, to widen the root, such as a repository whose schemas
    /// share files across folders, resolved to its real path once; a
    /// relative one is relative to the directory of the root file's real
    /// path. Relative imports never go above it (`import-outside-root`) and
    /// follow no symbolic link (`import-not-found`), and messages show
    /// paths relative to it. None: the directory of the root file's real
    /// path. A root that doesn't contain the root file is
    /// `import-outside-root` (without a place), one that doesn't exist
    /// `import-not-found`.
    pub root: Option<&'a Path>,
    /// Leave the attributes of every file out, as if they weren't written:
    /// decoding is the same (spec §15). For tests of that.
    pub without_attributes: bool,
}

impl Default for Options<'_> {
    fn default() -> Self {
        Options { packages: &NoImports, path: None, id: None, root: None, without_attributes: false }
    }
}

/// A type definition, in the file a schema was loaded from or imported into it.
#[derive(Debug, Clone)]
pub struct Definition {
    /// Its name in the file (imported types keep their names).
    pub name: Arc<str>,
    /// Its id (spec §13.3): `@haus-fmt/money@1#Money`, `./shop/order#Order`.
    pub id: Arc<str>,
    pub params: Arc<[Arc<str>]>,
    /// The `//` comment lines just above it.
    pub doc: Arc<str>,
    pub deprecated: Option<Deprecation>,
    /// The type; for a generic type, its template: the type applied to its
    /// parameters ([`Type::Param`]), in which other generic types are
    /// [`Type::Applied`].
    pub template: InstanceId,
}

/// A schema package a schema reaches, directly or through other packages.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SchemaPackage {
    /// `@haus-fmt/money`.
    pub name: String,
    /// The version of its manifest: `1.2.0`.
    pub version: String,
    /// Its directory (a real path).
    pub dir: PathBuf,
}

/// A schema file, its imports resolved and every rule of spec §14 checked.
#[derive(Debug, Clone)]
pub struct Schema {
    types: Vec<Type>,
    /// Those of the definitions first, by their numbers.
    instances: Vec<Instance>,
    /// The keys and tags of its records and variants.
    pub(crate) names: Names,
    /// The file's own definitions in source order, then the imported ones.
    definitions: Vec<Definition>,
    /// Each name's first definition in `definitions`.
    by_name: HashMap<Arc<str>, usize>,
    own: usize,
    warnings_left_out: usize,
    packages: Vec<SchemaPackage>,
    files: Vec<SchemaFile>,
    /// Per definition, its type's rule, if it has one (spec/rules.md);
    /// empty while the schema is loaded, and for one without rules.
    type_rules: Vec<Option<TypeRule>>,
    pub(crate) costs: Costs,
    /// Which types have a `Secret` below them, found at the first issue that asks.
    secrets: OnceLock<Secrets>,
}

/// What a schema costs to load, and its rules to check: what the compile
/// report gives (test-suite/rules/formats.md, Appendix B). The standard modules it imports
/// are not in it.
#[derive(Debug, Clone, Default)]
pub(crate) struct Costs {
    pub schema: Cost,
    /// The entries of each definition, by its id.
    pub definitions: Vec<(Arc<str>, u64)>,
    /// The rules, each with its type's id.
    pub rules: Vec<(Arc<str>, Certificate)>,
    /// The named patterns' definitions, by their ids: `./schema#date`.
    pub patterns: Vec<(String, Use)>,
}

/// A type's rule in the rule language: its file's compiled rules, and its index there.
#[derive(Debug, Clone)]
pub(crate) struct TypeRule {
    pub(crate) program: Arc<haus::rules::Program>,
    pub(crate) index: usize,
}

/// A file a schema loaded: the root, or a file or package it imports,
/// directly or not. Code generators make one module of each.
#[derive(Debug, Clone)]
pub struct SchemaFile {
    /// Its real path; None for a schema given as text and for a standard
    /// module.
    pub path: Option<PathBuf>,
    /// Its id (spec §13.3): `@haus-fmt/money@1`, `shop/src/common`,
    /// `std/uuid`; None for a schema given as text without one.
    pub id: Option<String>,
    /// The package's name, for a package's `schema.haus`; None for a file outside packages.
    pub package: Option<String>,
    /// Its text, as read: each file is read once for a schema (spec §13.3).
    pub text: String,
    /// Its own definitions in source order, then the ones it imports.
    definitions: Vec<Definition>,
    own: usize,
    warnings: Vec<Warning>,
    /// Its rules in the rule language, compiled (spec/rules.md); None for a file without rules.
    rules: Option<Arc<Compiled>>,
}

impl SchemaFile {
    /// The file's rules in the rule language, compiled (spec/rules.md), if
    /// it has any: each of its own types with a rule has an index in the
    /// program ([`Compiled::rule_of`]).
    pub fn rules(&self) -> Option<&Compiled> {
        self.rules.as_deref()
    }

    /// The file's own definitions, in source order.
    pub fn definitions(&self) -> &[Definition] {
        &self.definitions[..self.own]
    }

    /// The types the file imports from packages, files and std/uuid (not
    /// std/time, whose types are built in), by the name they have in it.
    pub fn imported(&self) -> &[Definition] {
        &self.definitions[self.own..]
    }

    /// Whether it is a standard module loaded from its text (`std/uuid`,
    /// spec §13.2), which ships with haus: code generators don't generate it.
    pub fn is_standard(&self) -> bool {
        self.path.is_none() && self.package.is_none() && self.id.as_deref().is_some_and(|id| id.starts_with("std/"))
    }

    /// What to point out in the file, in source order (as [`Schema::warnings`]).
    pub fn warnings(&self) -> &[Warning] {
        &self.warnings
    }
}

impl Schema {
    /// A schema whose imports are std modules only.
    pub fn parse(text: &str) -> Result<Schema> {
        Schema::parse_with(text, &Options::default())
    }

    /// A schema, with `options`: the packages it imports found by
    /// `options.packages`, its files next to `options.path`.
    ///
    /// A text of more than 1 MiB is `file-too-large`, as a file is (spec §13.3).
    pub fn parse_with(text: &str, options: &Options) -> Result<Schema> {
        if let Some(reason) = syntax::too_large(text) {
            return Err(Error::new(Code::FileTooLarge, reason));
        }
        let mut files = FileCache::new();
        files.count_given(Path::new(TEXT_SCHEMA_ID), text.len())?;
        Loader::new(options, files).run(text)
    }

    /// The schema file at `path`: its relative imports next to it, the
    /// packages it imports found by `packages`.
    pub fn load(path: impl AsRef<Path>, packages: &dyn Locator) -> Result<Schema> {
        Schema::load_with(path, &Options { packages, ..Options::default() })
    }

    /// The schema of `sources`, with `options` (their packages, rules and
    /// root): compiled without reading any file (see [`Schema::compile`]).
    pub(crate) fn compile_sources(sources: &Sources, options: &Options) -> Result<Schema> {
        let text = sources.files.get(&sources.entry).cloned().unwrap_or_default();
        let shown = files::relative(&sources.root, &sources.entry);
        let mut files = FileCache::new();
        let manifest = sources.entry_package.as_ref().map_or(0, |found| found.manifest_text.len());
        files.count_given(&sources.entry, text.len() + manifest)?;
        let mut loader = Loader::new(options, files);
        loader.sources = Some(sources);
        loader.run(&text).map_err(|e| if e.path().is_some() { e } else { e.in_file(&shown) })
    }

    /// [`Schema::load`] with options; `options.path` is `path`.
    pub fn load_with(path: impl AsRef<Path>, options: &Options) -> Result<Schema> {
        let path = path.as_ref();
        let mut files = FileCache::new();
        let real = files::root_path(path)?;
        // A root option that doesn't contain the file is reported at no place,
        // before the file is read (spec §13.3, "The root").
        let root = files::build_root(&real, options.root)?;
        // Its names are path names, checked before it is read (spec §13.3, packages.identity.entry-names).
        files::entry_names(&root, &real)?;
        let text = files::read_root(path, &real, &mut files)?;
        // An error in the entry file names it relative to the root, like every
        // other path in messages (spec §13.3, packages.root.relative-messages).
        let shown = files::relative(&root, &real);
        Loader::new(&Options { path: Some(path), root: Some(&root), ..*options }, files)
            .run(&text)
            .map_err(|e| if e.path().is_some() { e } else { e.in_file(&shown) })
    }

    /// Every schema package the schema reaches, by name.
    pub fn packages(&self) -> &[SchemaPackage] {
        &self.packages
    }

    /// The rule that decoding checks on values of the instance `id`, whose
    /// body is no name, if its type has one: a rule stands on a definition
    /// without parameters.
    #[inline]
    pub(crate) fn type_rule(&self, id: InstanceId) -> Option<&TypeRule> {
        self.type_rules.get(id.index())?.as_ref()
    }

    /// Which types have a `Secret` below them.
    pub(crate) fn secrets(&self) -> &Secrets {
        self.secrets.get_or_init(|| Secrets::of(self))
    }

    pub(crate) fn types(&self) -> &[Type] {
        &self.types
    }

    /// What the schema costs to load (spec §14, "The load cost").
    pub fn load_cost(&self) -> Cost {
        self.costs.schema
    }

    /// Every file the schema loaded: the root first, then the files and
    /// packages it imports, directly or not, each once.
    pub fn files(&self) -> &[SchemaFile] {
        &self.files
    }

    /// The file's own definitions, in source order.
    pub fn definitions(&self) -> &[Definition] {
        &self.definitions[..self.own]
    }

    /// The types the file imports, by the name they have in it.
    pub fn imported(&self) -> &[Definition] {
        &self.definitions[self.own..]
    }

    /// The definition called `name` in the file, its own or imported.
    pub fn definition(&self, name: &str) -> Option<&Definition> {
        self.by_name.get(name).map(|&i| &self.definitions[i])
    }

    /// The type with the number `id`.
    #[inline]
    pub fn ty(&self, id: TypeId) -> &Type {
        &self.types[id.index()]
    }

    #[inline]
    pub fn instance(&self, id: InstanceId) -> &Instance {
        &self.instances[id.index()]
    }

    /// What to point out in the file (not in the files it imports), in source
    /// order: attributes this version doesn't define, uses of deprecated
    /// types, spreads that drop a rule (`spread-drops-rule`), types without a
    /// value (`uninhabited-type`), record cases with no schema-based JSON
    /// form (`no-json-form`). At most [`MAX_WARNINGS`] for all its files.
    pub fn warnings(&self) -> &[Warning] {
        self.files[0].warnings()
    }

    /// How many warnings of all its files are not reported, over [`MAX_WARNINGS`].
    pub fn warnings_left_out(&self) -> usize {
        self.warnings_left_out
    }

    /// The type a reference stands for: a record, a variant, … One step,
    /// however many names it goes through.
    #[inline]
    pub fn resolve(&self, id: TypeId) -> &Type {
        self.ty(self.resolved(id))
    }

    /// [`Schema::resolve`], by its number.
    #[inline]
    pub(crate) fn resolved(&self, id: TypeId) -> TypeId {
        match self.ty(id) {
            Type::Ref(name) => self.instance(self.instance(*name).head).body,
            _ => id,
        }
    }

    /// A short description of a type, as in a schema: `Array Line`,
    /// `Maybe Int`, `one of A, B` (for messages). It has a bounded length
    /// (spec §9, item 2): names are cut, and so are arguments of names
    /// nested deeper than two levels, those after the first few, and types
    /// nested deep.
    pub fn describe(&self, ty: TypeId) -> String {
        self.describe_at(ty, 0, 0)
    }

    /// [`Schema::describe`], inside so many types, so many of them names with arguments.
    fn describe_at(&self, ty: TypeId, inside: usize, names: usize) -> String {
        const DEEP: usize = 6;
        const NAMES: usize = 2;
        const ARGS: usize = 4;
        let part = |ty: TypeId, names: usize| match inside < DEEP && names <= NAMES {
            true => {
                let d = self.describe_at(ty, inside + 1, names);
                if d.contains(' ') { format!("({d})") } else { d }
            }
            false => "…".to_owned(),
        };
        let applied = |id: InstanceId, args: &[TypeId]| {
            let shown = args.iter().take(ARGS).map(|&a| format!(" {}", part(a, names + 1)));
            let more = if args.len() > ARGS { " …" } else { "" };
            quote(&self.instance(id).name) + &shown.collect::<String>() + more
        };
        match self.ty(ty) {
            Type::Builtin(b) => b.name().into(),
            Type::Time(name) => (*name).into(),
            Type::Array(item) => format!("Array {}", part(*item, names)),
            Type::Map(value) => format!("Map {}", part(*value, names)),
            Type::Maybe(item) => format!("Maybe {}", part(*item, names)),
            Type::Secret(item) => format!("Secret {}", part(*item, names)),
            Type::Record(_) => "a record".into(),
            Type::Variant(v) => tags(v),
            Type::Ref(id) => applied(*id, &self.instance(*id).args),
            Type::Applied(id, args) => applied(*id, args),
            Type::Param(name) => quote(name),
        }
    }
}

/// The tags of a variant, for messages: `one of A, B`, or `any tag` for `< >`.
pub(crate) fn tags(v: &Variant) -> String {
    let names: Vec<String> = v.cases.iter().take(6).map(|c| quote(&c.tag)).collect();
    match v.cases.len() {
        0 => "any tag".into(),
        n if n > 6 => format!("one of {}, …", names.join(", ")),
        _ => format!("one of {}", names.join(", ")),
    }
}

// ── loading ──────────────────────────────────────────────────

/// One schema file: the root, or one it imports (directly or not).
struct Unit {
    text: String,
    file: syntax::File,
    /// Its real path, if it is a file.
    path: Option<PathBuf>,
    /// The package's name, for a package's `schema.haus`.
    package: Option<String>,
    id: Option<String>,
    /// Where it was first imported: the importing file, the import's offset there, the module as written.
    origin: Option<(usize, usize, String)>,
    /// Its own definitions, by name: what other files can import.
    own: HashMap<String, usize>,
    /// Every named type in scope, its own and imported ones: (file, definition).
    scope: HashMap<String, (usize, usize)>,
    /// Types imported from std/time.
    std: HashMap<String, &'static str>,
    /// A standard module, imported: it adds nothing to the load cost.
    standard: bool,
    /// Its imports are still being loaded: one that names it again is a cycle.
    loading: bool,
}

/// A part of loading files that waits for what is loaded before it. The
/// files that imports reach are read in the order a walk down the imports
/// meets them, but from a list of what is left: a chain of imports takes no stack.
enum Task {
    /// The imports of a file from the one at `next` on, then its own types.
    Imports { unit: usize, next: usize },
    /// The names of the import `import` of `unit` in scope, from the file `dep`, which is loaded.
    Names { unit: usize, import: usize, dep: usize },
    /// The imports of a copy of a package from the one at `next` on
    /// ([`Loader::copy_imports`]), errors reported at `pos` of `unit`.
    Copy { unit: usize, pos: usize, label: String, original: usize, copy: PathBuf, next: usize },
}

/// What is wrong, at an offset of a file.
#[derive(Debug)]
pub(crate) struct Fail {
    pub unit: usize,
    pub pos: usize,
    pub code: Code,
    pub reason: String,
}

fn fail<T>(unit: usize, pos: usize, code: Code, reason: impl Into<String>) -> Result<T, Fail> {
    Err(Fail { unit, pos, code, reason: reason.into() })
}

/// A package a schema reaches: one per name.
struct Reached {
    /// Its `schema.haus`.
    path: PathBuf,
    found: Rc<Found>,
    text: Rc<str>,
}

struct Loader<'a> {
    options: &'a Options<'a>,
    units: Vec<Unit>,
    /// Files by real path, loaded once each.
    by_path: HashMap<PathBuf, usize>,
    /// Packages by name.
    packages: BTreeMap<String, Reached>,
    /// The build's root: the ids of files outside packages are their paths from it.
    base: Option<PathBuf>,
    /// What is left to do, the last first.
    todo: Vec<Task>,
    /// Every file read, each once.
    files: FileCache,
    /// The `schema.haus` of copies of packages (identical to the one
    /// loaded), whose imports were resolved too.
    copies: HashSet<PathBuf>,
    /// The standard modules loaded from their texts (std/uuid), by module.
    standard: HashMap<String, usize>,
    /// The files and packages compiled, as values: no file is read.
    sources: Option<&'a Sources>,
}

impl<'a> Loader<'a> {
    fn new(options: &'a Options<'a>, files: FileCache) -> Loader<'a> {
        Loader {
            options,
            units: vec![],
            by_path: HashMap::new(),
            packages: BTreeMap::new(),
            base: None,
            todo: vec![],
            files,
            copies: HashSet::new(),
            standard: HashMap::new(),
            sources: None,
        }
    }

    /// The file a relative import `module` of the file at `from` (of `unit`)
    /// names, among `sources`: compiled without reading files.
    fn memory_file(
        &mut self,
        sources: &Sources,
        module: &str,
        from: Option<&Path>,
        unit: usize,
    ) -> Result<files::Source> {
        if let Some(name) = &self.units[unit].package {
            let reason = format!("the schema of {} can't import files, only packages by name", quote(name));
            return Err(Error::new(Code::PackagePath, reason));
        }
        let from = from.ok_or_else(|| {
            Error::new(Code::ImportUnavailable, "a schema read from text imports no files (give its files as sources)")
        })?;
        self.files.once(Some(from), module, |files| {
            let (path, text) = sources.file(module, from)?;
            files.count_given(&path, text.len())?;
            Ok(files::Source { path, text: text.into(), package: None })
        })
    }

    /// An error in a file, as an error of the root file: errors inside an
    /// imported file are reported at the import, with their place in that file.
    fn lift(&self, mut f: Fail) -> Error {
        loop {
            let unit = &self.units[f.unit];
            let e = syntax::error(&unit.text, f.pos, f.code, f.reason);
            match &unit.origin {
                None => return Error::from(e),
                Some((parent, pos, module)) => {
                    f = Fail {
                        unit: *parent,
                        pos: *pos,
                        code: e.code,
                        reason: format!("{module} ({}:{}): {}", e.line, e.column, e.reason),
                    };
                }
            }
        }
    }

    fn run(mut self, text: &str) -> Result<Schema> {
        // Compiling sources reads no file: their paths are real already, or made from data.
        let memory = self.sources.is_some();
        let real = |dir: &Path| match memory {
            true => dir.to_owned(),
            false => dir.canonicalize().unwrap_or_else(|_| dir.to_owned()),
        };
        let path = self.options.path.map(real);
        self.base = match (self.sources, &path) {
            (Some(sources), _) => Some(sources.root.clone()),
            (None, Some(path)) => Some(files::build_root(path, self.options.root)?),
            (None, None) => None,
        };
        if let Some(root) = &self.base {
            self.files.set_root(root.clone());
        }
        // The names on the entry file's path are path names (spec §13.3, packages.identity.entry-names).
        if let (Some(root), Some(path)) = (&self.base, &path) {
            files::entry_names(root, path)?;
            self.files.set_entry(path.clone());
        }
        let package = match (self.sources, &path) {
            (Some(sources), _) => sources.entry_package.clone(),
            (None, Some(path)) => files::package_of(path, &mut self.files)?,
            (None, None) => None,
        };
        let id = match (&package, &path, self.options.id) {
            // A package's schema.haus as the entry file is that package (spec §13.3, packages.identity.entry-package).
            (Some(found), _, _) => Some(found.manifest.id()),
            (None, Some(path), _) => Some(self.app_id(path)),
            // A standard module's own text, given with its id (as the generators of
            // the standard modules' code load it): the module's id, never a file's.
            (None, None, Some(id)) if crate::std_module(id) == Some(text) => Some(id.to_owned()),
            (None, None, Some(id)) => Some(files::file_id(id.to_owned())),
            (None, None, None) => Some(TEXT_SCHEMA_ID.to_owned()),
        };
        let name = package.as_ref().map(|found| found.manifest.name.clone());
        if let (Some(found), Some(path)) = (package, &path) {
            self.given_copy(&found, path, text)?;
            let reached = Reached { path: path.clone(), found: Rc::new(found), text: text.into() };
            self.packages.insert(reached.found.manifest.name.clone(), reached);
        }
        self.load(text.to_owned(), path, name, id, None)?;
        while let Some(task) = self.todo.pop() {
            match task {
                Task::Imports { unit, next } => self.imports(unit, next)?,
                Task::Names { unit, import, dep } => self.bring_all(unit, import, dep)?,
                Task::Copy { unit, pos, label, original, copy, next } => {
                    self.copied_import(unit, pos, label, original, copy, next)?;
                }
            }
        }
        // A manifest with the field `rules` of packages.md 0.2: its rules would go unchecked.
        let packages = self
            .packages
            .values()
            .map(|r| {
                let manifest = &r.found.manifest;
                manifest.rules_field().map_err(|reason| Error::new(Code::PackageManifest, reason))?;
                Ok(SchemaPackage {
                    name: manifest.name.clone(),
                    version: manifest.version.clone(),
                    dir: r.found.dir.clone(),
                })
            })
            .collect::<Result<Vec<_>>>();
        let compiled = compile(&self.units, &Unresolved::default(), STEPS).map_err(|w| self.lift(w.fail))?;
        Ok(Schema { packages: packages?, ..compiled })
    }

    /// The id of a file outside packages (spec §13.3, packages.identity.file-prefix):
    /// `./` and its path from the build's root without `.schema.haus`, the same in every binding.
    fn app_id(&self, path: &Path) -> String {
        match &self.base {
            Some(root) => files::file_id(files::relative_id(root, path)),
            None => files::file_id(path.display().to_string()),
        }
    }

    /// The entry file's package (the entry file is its `schema.haus`) is
    /// given to the build as by its directory (spec §13.3,
    /// packages.identity.entry-package): a package given with its name is
    /// the same package, or a second one, `duplicate-package`, whether a file
    /// imports the name or not; one found in a folder is replaced by it.
    fn given_copy(&mut self, entry: &Found, path: &Path, text: &str) -> Result<()> {
        let name = &entry.manifest.name;
        match self.options.packages.locate_in(name, Some(path), &mut self.files) {
            Ok(location) if !location.scanned => {}
            _ => return Ok(()),
        }
        let Ok(given) = files::package(self.options.packages, name, Some(path), &mut self.files) else {
            return Ok(());
        };
        match &given.package {
            Some(other)
                if given.path != path && (other.manifest_text != entry.manifest_text || *given.text != *text) =>
            {
                let (a, b) = (self.files.shown(&entry.dir), self.files.shown(&other.dir));
                Err(duplicate((&entry.manifest, &a), (&other.manifest, &b)))
            }
            _ => Ok(()),
        }
    }

    /// Parse a file, whose imports are loaded next, and then its scope built.
    fn load(
        &mut self,
        text: String,
        path: Option<PathBuf>,
        package: Option<String>,
        id: Option<String>,
        origin: Option<(usize, usize, String)>,
    ) -> Result<usize> {
        let file = match syntax::parse(&text) {
            Ok(file) => file,
            Err(e) => {
                return Err(match origin {
                    None => Error::from(e),
                    Some((parent, pos, module)) => self.lift(Fail {
                        unit: parent,
                        pos,
                        code: e.code,
                        reason: format!("{module} ({}:{}): {}", e.line, e.column, e.reason),
                    }),
                });
            }
        };
        let file = if self.options.without_attributes { syntax::without_attributes(file) } else { file };
        let unit = self.units.len();
        if let Some(path) = &path {
            self.by_path.insert(path.clone(), unit);
        }
        self.units.push(Unit {
            text,
            file,
            path,
            package,
            id,
            origin,
            own: HashMap::new(),
            scope: HashMap::new(),
            std: HashMap::new(),
            standard: false,
            loading: true,
        });
        self.todo.push(Task::Imports { unit, next: 0 });
        Ok(unit)
    }

    /// The imports of a file from the one at `next` on, up to the first of a
    /// file: the rest wait for it. After the last, its own types are in scope.
    fn imports(&mut self, unit: usize, next: usize) -> Result<()> {
        for i in next..self.units[unit].file.imports.len() {
            let imp = &self.units[unit].file.imports[i].clone();
            let at = |code: Code, reason: String| Fail { unit, pos: imp.pos, code, reason };
            if let Some(module) = imp.module.strip_prefix("std/") {
                if module == "money" {
                    // The first few: a message has a bounded length (spec §9, item 2).
                    let names: Vec<String> = imp.names.iter().take(10).map(|(n, _)| quote(n)).collect();
                    let names = names.join(", ") + if imp.names.len() > 10 { ", …" } else { "" };
                    let reason = format!(
                        "std/money is no longer a standard module; it is the package @haus-fmt/money: import @haus-fmt/money ({names})"
                    );
                    return Err(self.lift(at(Code::UnknownModule, reason)));
                }
                if module == "time" {
                    for (n, pos) in &imp.names {
                        let Some(&t) = STD_TIME.iter().find(|t| *t == n) else {
                            let reason = format!("std/time has no type {} (it has {})", quote(n), STD_TIME.join(", "));
                            return Err(self.lift(Fail { unit, pos: *pos, code: Code::UnknownImport, reason }));
                        };
                        self.bring(unit, n, *pos, None, Some(t))?;
                    }
                    continue;
                }
                let Some(text) = crate::std_module(&imp.module) else {
                    let known: Vec<&str> = crate::STD_MODULES.iter().map(|(m, _)| *m).collect();
                    let reason = format!(
                        "unknown standard module {} (there are {})",
                        quote_module(&imp.module),
                        known.join(" and ")
                    );
                    return Err(self.lift(at(Code::UnknownModule, reason)));
                };
                self.todo.push(Task::Imports { unit, next: i + 1 });
                let names = self.todo.len();
                let dep = self.standard(unit, imp, text)?;
                self.todo.insert(names, Task::Names { unit, import: i, dep });
                return Ok(());
            }
            let is_module = (imp.module.starts_with('@') && imp.module.contains('/'))
                || imp.module.starts_with("./")
                || imp.module.starts_with("../");
            if !is_module {
                let reason = format!(
                    "unknown module {}: import std/…, a package @org/name or a file ./name",
                    quote_module(&imp.module)
                );
                return Err(self.lift(at(Code::UnknownModule, reason)));
            }
            // The file first, then its names, then the imports after this one.
            self.todo.push(Task::Imports { unit, next: i + 1 });
            let names = self.todo.len();
            let dep = self.import(unit, imp)?;
            self.todo.insert(names, Task::Names { unit, import: i, dep });
            return Ok(());
        }
        self.units[unit].loading = false;
        self.own_types(unit).map_err(|f| self.lift(f))
    }

    /// Puts the names that the import `import` of `unit` takes from the file `dep` in scope.
    fn bring_all(&mut self, unit: usize, import: usize, dep: usize) -> Result<()> {
        let imp = &self.units[unit].file.imports[import].clone();
        for (n, pos) in &imp.names {
            let Some(&d) = self.units[dep].own.get(n) else {
                // The first few: a message has a bounded length (spec §9, item 2).
                let types = &self.units[dep].file.types;
                let has: Vec<String> = types.iter().take(10).map(|t| quote(&t.name)).collect();
                let more = if types.len() > 10 { ", …" } else { "" };
                let list = if has.is_empty() { String::new() } else { format!(" (it has {}{more})", has.join(", ")) };
                let n = quote(n);
                let reason = format!("{} has no type {n}{list}", quote_module(&imp.module));
                return Err(self.lift(Fail { unit, pos: *pos, code: Code::UnknownImport, reason }));
            };
            self.bring(unit, n, *pos, Some((dep, d)), None)?;
        }
        Ok(())
    }

    /// The standard module `imp` names (`std/uuid`), whose text is `text`,
    /// loaded once for the schema: a file with the module as its id, so its
    /// types are `std/uuid#Uuid`.
    fn standard(&mut self, unit: usize, imp: &syntax::Import, text: &str) -> Result<usize> {
        if let Some(&loaded) = self.standard.get(&imp.module) {
            return Ok(loaded);
        }
        let origin = Some((unit, imp.pos, imp.module.clone()));
        let loaded = self.load(text.to_owned(), None, None, Some(imp.module.clone()), origin)?;
        self.units[loaded].standard = true;
        self.standard.insert(imp.module.clone(), loaded);
        Ok(loaded)
    }

    /// Puts an imported name in scope, once.
    fn bring(
        &mut self,
        unit: usize,
        name: &str,
        pos: usize,
        def: Option<(usize, usize)>,
        std: Option<&'static str>,
    ) -> Result<()> {
        if self.units[unit].scope.contains_key(name) || self.units[unit].std.contains_key(name) {
            let reason = format!("{} is imported twice", quote(name));
            return Err(self.lift(Fail { unit, pos, code: Code::DuplicateImport, reason }));
        }
        let u = &mut self.units[unit];
        if let Some(def) = def {
            u.scope.insert(name.to_owned(), def);
        }
        if let Some(t) = std {
            u.std.insert(name.to_owned(), t);
        }
        Ok(())
    }

    /// The file an import names, loaded.
    fn import(&mut self, unit: usize, imp: &syntax::Import) -> Result<usize> {
        let from = self.units[unit].path.clone();
        // The import as written, quoted (spec §9.2, cut at 40); a relative import's message then
        // gives the path it resolves to from the root, whole (§13.3, packages.root.import-in-messages).
        self.import_from(unit, imp.pos, &imp.module, &quote_module(&imp.module), from)
    }

    /// The file `module` names for the file at `from`, loaded; errors are
    /// reported at offset `pos` of `unit`, for the import `label`.
    fn import_from(
        &mut self,
        unit: usize,
        pos: usize,
        module: &str,
        label: &str,
        from: Option<PathBuf>,
    ) -> Result<usize> {
        let at = |code: Code, reason: String| Fail { unit, pos, code, reason };
        // `@org/name@2`: the package, and the major version wanted.
        let (name, wanted) = match module.rsplit_once('@') {
            Some((name, major))
                if module.starts_with('@')
                    && name.len() > 1
                    && !major.is_empty()
                    && major.bytes().all(|b| b.is_ascii_digit()) =>
            {
                (name, Some(major))
            }
            _ => (module, None),
        };
        self.files.set_files(self.schema_files());
        let found = match (name.starts_with('@'), self.sources) {
            (true, _) => files::package(self.options.packages, name, from.as_deref(), &mut self.files),
            (false, None) => files::file(name, from.as_deref(), self.units[unit].package.as_deref(), &mut self.files),
            (false, Some(sources)) => self.memory_file(sources, name, from.as_deref(), unit),
        };
        // A locator's error without a code (an application's locator) leaves the import unavailable.
        let found = found.map_err(|e| {
            let code = e.code().unwrap_or(Code::ImportUnavailable);
            // The former official package (spec §13.2, prelude.std.uuid-moved).
            let moved = match (name, code) {
                ("@haus-fmt/uuid", Code::ImportNotFound) => format!("; {}", syntax::UUID_MOVED),
                _ => String::new(),
            };
            self.lift(at(code, format!("can't import {label}: {}{moved}", e.reason())))
        })?;
        if let (Some(wanted), Some(package)) = (wanted, &found.package) {
            let version = quote(&package.manifest.version);
            if package.manifest.major() != wanted {
                let reason = format!("{label} wants major version {}, but version {version} was found", quote(wanted));
                return Err(self.lift(at(Code::ImportVersion, reason)));
            }
        }
        // One package per name (spec §13.3): copies with the same files, whose
        // imports reach the same packages, are one.
        let mut copy = None;
        let path = match &found.package {
            Some(new) => match self.packages.get(&new.manifest.name) {
                Some(old) if old.path == found.path => old.path.clone(),
                Some(old) if old.found.manifest_text == new.manifest_text && old.text == found.text => {
                    copy = Some(found.path.clone());
                    old.path.clone()
                }
                Some(Reached { found: old, .. }) => {
                    let (old_dir, new_dir) = (self.files.shown(&old.dir), self.files.shown(&new.dir));
                    let e = duplicate((&old.manifest, &old_dir), (&new.manifest, &new_dir));
                    return Err(self.lift(at(Code::DuplicatePackage, format!("can't import {label}: {}", e.reason()))));
                }
                None => found.path.clone(),
            },
            None => found.path.clone(),
        };
        if let Some(&cached) = self.by_path.get(&path) {
            if self.units[cached].loading {
                let reason = format!("import cycle: {label} imports this file again");
                return Err(self.lift(at(Code::ImportCycle, reason)));
            }
            if let Some(copy) = copy {
                self.copy_imports(unit, pos, label, cached, copy)?;
            }
            return Ok(cached);
        }
        // A file given as a value: one read from files was refused before it was opened.
        if self.schema_files() >= MAX_FILES {
            return Err(self.lift(at(Code::TooManyFiles, Together::Files.error().reason().to_owned())));
        }
        let origin = Some((unit, pos, label.to_owned()));
        match found.package {
            Some(package) => {
                let (name, id) = (package.manifest.name.clone(), package.manifest.id());
                let reached = Reached { path: path.clone(), found: package, text: found.text.clone() };
                self.packages.insert(name.clone(), reached);
                self.load(found.text.to_string(), Some(path), Some(name), Some(id), origin)
            }
            None => {
                let id = self.app_id(&path);
                self.load(found.text.to_string(), Some(path), None, Some(id), origin)
            }
        }
    }

    /// The imports of a copy of a package (its `schema.haus` at `copy`),
    /// identical to the package loaded as `original`: resolved from the
    /// copy's place, with its own checks, they must reach the same packages
    /// (spec §13.3). Errors are reported at the import `label` of `unit`.
    fn copy_imports(&mut self, unit: usize, pos: usize, label: &str, original: usize, copy: PathBuf) -> Result<()> {
        if !self.copies.insert(copy.clone()) {
            return Ok(());
        }
        if self.schema_files() > MAX_FILES {
            let reason = Together::Files.error().reason().to_owned();
            return Err(self.lift(Fail { unit, pos, code: Code::TooManyFiles, reason }));
        }
        self.todo.push(Task::Copy { unit, pos, label: label.to_owned(), original, copy, next: 0 });
        Ok(())
    }

    /// How many schema files the schema has, copies of packages included;
    /// the standard modules, built in, are none.
    fn schema_files(&self) -> usize {
        self.units.len() - self.standard.len() + self.copies.len()
    }

    /// The first import of a package from the one at `next` on of the copy
    /// `copy`; those after it wait for it.
    fn copied_import(
        &mut self,
        unit: usize,
        pos: usize,
        label: String,
        original: usize,
        copy: PathBuf,
        next: usize,
    ) -> Result<()> {
        let mut rest = self.units[original].file.imports.iter().enumerate().skip(next);
        let Some((i, module)) = rest.find(|(_, m)| m.module.starts_with('@')).map(|(i, m)| (i, m.module.clone()))
        else {
            return Ok(());
        };
        let dir = copy.parent().map(shown).unwrap_or_default();
        let inside = format!("{label} (its copy in {dir} imports {})", quote_module(&module));
        self.todo.push(Task::Copy { unit, pos, label, original, copy: copy.clone(), next: i + 1 });
        self.import_from(unit, pos, &module, &inside, Some(copy)).map(drop)
    }

    /// The file's own definitions: in scope, unless a name is also imported.
    fn own_types(&mut self, unit: usize) -> Result<(), Fail> {
        let u = &mut self.units[unit];
        for (d, def) in u.file.types.iter().enumerate() {
            if u.scope.contains_key(&def.name) || u.std.contains_key(&def.name) {
                let reason = format!("type {} is already imported", quote(&def.name));
                return fail(unit, def.pos, Code::DuplicateType, reason);
            }
            u.own.insert(def.name.clone(), d);
        }
        for (name, &d) in &u.own {
            u.scope.insert(name.clone(), (unit, d));
        }
        Ok(())
    }
}

// ── compiling ────────────────────────────────────────────────

/// The schema of one file of the batch format of test-suite/rules/formats.md, Appendix A, by
/// itself: its imports are not resolved, and `leave` are its definitions
/// whose types don't resolve.
pub(crate) fn compile_alone(text: &str, file: syntax::File, leave: &Unresolved) -> Result<Schema, Wrong> {
    compile(&[alone(text, file)], leave, STEPS)
}

/// A file by itself, its imports not resolved.
fn alone(text: &str, file: syntax::File) -> Unit {
    let mut own = HashMap::new();
    for (d, def) in file.types.iter().enumerate() {
        own.entry(def.name.clone()).or_insert(d);
    }
    let scope = own.iter().map(|(name, &d)| (name.clone(), (0, d))).collect();
    Unit {
        text: text.to_owned(),
        file,
        path: None,
        package: None,
        id: Some(TEXT_SCHEMA_ID.to_owned()),
        origin: None,
        own,
        scope,
        std: HashMap::new(),
        standard: false,
        loading: false,
    }
}

/// The schema of the files `units`, the root first: every rule of spec §14
/// checked, its types made, and the rules of its files loaded (spec/rules.md
/// §8), all within one load budget, which allows `steps` steps for each byte
/// of the files and each unit of the cost.
fn compile(units: &[Unit], leave: &Unresolved, steps: u64) -> Result<Schema, Wrong> {
    let budget = Budget::new(units.iter().map(|u| u.text.len()).sum(), steps);
    let sources: Vec<Source> = (units.iter())
        .map(|u| Source {
            file: &u.file,
            id: u.id.as_deref().unwrap_or_default(),
            scope: &u.scope,
            time: &u.std,
            standard: u.standard,
        })
        .collect();
    let (graph, order) = Graph::new(&sources, leave, &budget)?;
    let types = instances::types(&graph, &order, &budget)?;
    let notices = notices(&graph, &types, units, &budget)?;
    let mut schema = Schema {
        types: types.types,
        instances: types.instances,
        names: Names::default(),
        definitions: vec![],
        by_name: HashMap::new(),
        own: 0,
        warnings_left_out: notices.left_out(),
        packages: vec![],
        files: files_of(units, &graph, &notices),
        type_rules: vec![],
        costs: Costs::default(),
        secrets: OnceLock::new(),
    };
    schema.names = graph.names.clone();
    schema.definitions = schema.files[0].definitions.clone();
    schema.own = schema.files[0].own;
    for (i, d) in schema.definitions.iter().enumerate() {
        schema.by_name.entry(d.name.clone()).or_insert(i);
    }
    let rules = rules(units, &graph, &schema, leave, &budget)?;
    let counted = graph.defs.iter().filter(|def| !def.standard);
    schema.costs.definitions = counted.map(|def| (def.id.clone(), def.size)).collect();
    schema.costs.schema = budget.paid(false);
    if rules.iter().any(Option::is_some) {
        schema.type_rules.resize(graph.defs.len(), None);
    }
    for (unit, compiled) in rules.into_iter().enumerate() {
        let Some(mut compiled) = compiled else { continue };
        for (certificate, (_, index)) in std::mem::take(&mut compiled.certificates).into_iter().zip(&compiled.types) {
            let rule = TypeRule { program: compiled.program.clone(), index: *index as usize };
            schema.type_rules[certificate.def as usize] = Some(rule);
            if !units[unit].standard {
                let id = graph.def(certificate.def).id.clone();
                schema.costs.rules.push((id, certificate));
            }
        }
        if !units[unit].standard {
            let id = units[unit].id.as_deref().unwrap_or_default();
            let named = compiled.patterns.iter().map(|(name, u)| (format!("{id}#{name}"), *u));
            schema.costs.patterns.extend(named);
        }
        schema.files[unit].rules = Some(Arc::new(compiled));
    }
    Ok(schema)
}

/// The rules of each file, loaded (spec/rules.md §8), the files it imports
/// first; None for a file without rules. `schema` decodes their examples,
/// with no rule yet.
fn rules(
    units: &[Unit],
    graph: &Graph,
    schema: &Schema,
    leave: &Unresolved,
    budget: &Budget,
) -> Result<Vec<Option<Compiled>>, Wrong> {
    let mut of_unit = vec![vec![]; units.len()];
    (0..).zip(&graph.defs).for_each(|(d, def)| of_unit[def.unit].push(d));
    let mut steps = Steps::default();
    let mut out = vec![None; units.len()];
    let wrong = |unit: usize, e: crate::rulelang::RuleError| Wrong {
        fail: Fail { unit, pos: e.pos, code: e.code, reason: e.message },
        def: None,
    };
    for (unit, u) in units.iter().enumerate().rev() {
        let file = &u.file;
        let ruled = !file.rules.definitions.is_empty() || file.types.iter().any(|t| t.rule.is_some());
        if !ruled && leave.left_out.is_empty() {
            continue;
        }
        let left_out = |place: usize| unit == 0 && leave.left_out.contains(&place);
        let types = of_unit[unit].iter().zip(&file.types).enumerate().map(|(place, (&def, t))| {
            (t.pos, Item::Type(TypeItem { def, rule: t.rule.as_deref(), left_out: left_out(place) }))
        });
        let definitions = file.rules.definitions.iter().map(|d| (d.pos(), Item::Rule(d)));
        let mut items: Vec<(usize, Item)> = types.chain(definitions).collect();
        items.sort_by_key(|(pos, _)| *pos);
        let items: Vec<Item> = items.into_iter().map(|(_, item)| item).collect();
        let loader = Rules::new(&file.rules.ast, graph, schema, budget, unit, u.standard, &mut steps);
        out[unit] = Some(loader.load(&items).map_err(|e| wrong(unit, e))?);
    }
    // Every reader counts, also of a type loaded after one that takes it apart (§7.5).
    for (unit, compiled) in out.iter_mut().enumerate() {
        for c in compiled.iter_mut().flat_map(|c| &mut c.certificates) {
            steps.sum(c, budget).map_err(|e| wrong(unit, e))?;
        }
    }
    Ok(out)
}

/// What to point out about a schema's files (spec §14, "Warnings").
fn notices(graph: &Graph, types: &Types, units: &[Unit], budget: &Budget) -> Result<Notices, Wrong> {
    let mut out = graph.notices.clone();
    // A standard module is haus's own.
    for (unit, u) in units.iter().enumerate().filter(|(_, u)| !u.standard) {
        u.file.warnings.iter().for_each(|(pos, code, reason)| out.add(unit, *pos, *code, || reason.clone()));
        out.leave_out(u.file.warnings_left_out);
    }
    let mut add = |def: u32, pos: usize, code: Code, reason: &dyn Fn() -> String| {
        let def = graph.def(def);
        if !def.standard {
            out.add(def.unit, pos, code, reason);
        }
    };
    for n in 0..graph.nodes.len() as u32 {
        let d = graph.node(n).def;
        graph.step(d, 1 + graph.members(n).len(), budget)?;
        for m in graph.members(n) {
            match m {
                // A type with a rule, also through an alias of it.
                &crate::graph::Member::Spread { def, pos } => {
                    let head = &types.instances[types.instances[def as usize].head.index()];
                    if graph.def(head.def).ruled {
                        add(d, pos, Code::SpreadDropsRule, &|| {
                            let name = quote(&graph.def(def).name);
                            format!(
                                "{name} has a rule, which a spread doesn't copy: a value that the rule rejects is \
                                 accepted here; to keep the rule, use {name} in a payload"
                            )
                        });
                    }
                }
                crate::graph::Member::Case { tag, args, pos, .. } => {
                    if let [arg] = args[..]
                        && graph.is_record(arg)
                        && let Some(field) = graph.shapes[graph.ends[arg as usize].node as usize].reserved
                    {
                        add(d, *pos, Code::NoJsonForm, &|| {
                            let tag = quote(tag);
                            format!("{tag} has a field named {field}, so it has no schema-based JSON form")
                        });
                    }
                }
                crate::graph::Member::Field { .. } => {}
            }
        }
    }
    for d in instances::uninhabited(graph, types, budget)? {
        let def = graph.def(d);
        add(d, def.pos, Code::UninhabitedType, &|| {
            format!("no value has the type {}: each would hold another one, without end", quote(&def.name))
        });
    }
    Ok(out)
}

/// The files as a schema gives them: their definitions and their warnings.
fn files_of(units: &[Unit], graph: &Graph, notices: &Notices) -> Vec<SchemaFile> {
    let mut first = vec![0; units.len()];
    for u in 1..units.len() {
        first[u] = first[u - 1] + units[u - 1].file.types.len();
    }
    let definition = |(u, place): (usize, usize)| {
        let d = first[u] + place;
        let def = &graph.defs[d];
        Definition {
            name: def.name.clone(),
            id: def.id.clone(),
            params: def.params.clone(),
            doc: units[u].file.types[place].doc.clone(),
            deprecated: def.deprecated.clone(),
            template: InstanceId(d as u32),
        }
    };
    let file = |(u, unit): (usize, &Unit)| {
        let own = unit.file.types.len();
        let mut imported: Vec<(&str, (usize, usize))> =
            unit.scope.iter().filter(|(_, (v, _))| *v != u).map(|(n, &at)| (n.as_str(), at)).collect();
        imported.sort_unstable();
        let own_types = (0..own).map(|place| (u, place));
        let offsets: Vec<usize> = notices.of(u).map(|(pos, _, _)| pos).collect();
        let warnings = notices.of(u).zip(positions(&unit.text, &offsets));
        SchemaFile {
            path: unit.path.clone(),
            id: unit.id.clone(),
            package: unit.package.clone(),
            text: unit.text.clone(),
            definitions: own_types.chain(imported.into_iter().map(|(_, at)| at)).map(definition).collect(),
            own,
            warnings: warnings
                .map(|((_, code, reason), (line, column))| {
                    Error::from(syntax::Error { code, reason: reason.to_owned(), line, column })
                })
                .collect(),
            rules: None,
        }
    };
    units.iter().enumerate().map(file).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The code of the error that `text` has, with so many steps for each byte and each unit of the cost.
    fn code(text: &str, steps: u64) -> Option<&'static str> {
        let file = syntax::parse(text).unwrap_or_else(|e| panic!("{e}"));
        compile(&[alone(text, file)], &Unresolved::default(), steps).err().map(|e| e.fail.code.as_str())
    }

    /// Another letter for each `i`.
    fn letter(i: usize) -> char {
        char::from_u32('一' as u32 + i as u32).unwrap_or_default()
    }

    /// `n` positions that any of them may follow.
    fn one_of(n: usize) -> String {
        format!("pattern p = ({} \"a\")*", lines(n, |i| format!("\"{}\" | ", letter(i))))
    }

    fn rule(conditions: &str) -> String {
        format!("type T = closed < T String > by \"t\" where T(s): {conditions} ok T(\"x\") bad T(\"y\")\n")
    }

    fn lines(n: usize, line: impl Fn(usize) -> String) -> String {
        (0..n).map(line).collect()
    }

    /// Without any steps for the text and the cost, large schemas stop at
    /// the meter, whichever part of loading takes the steps.
    #[test]
    fn every_part_of_loading_is_metered() {
        let shapes = [
            ("types", lines(20_000, |i| format!("type T{i} = {{ a: Int }}\n"))),
            ("spreads", format!("type E = {{}}\ntype T = {{ {} }}", "...E, ".repeat(70_000))),
            (
                "members copied",
                format!("type R = {{ {} }}\n", lines(500, |i| format!("f{i}: Int, ")))
                    + &lines(200, |i| format!("type T{i} = {{ ...R }}\n")),
            ),
            (
                "instances",
                format!("type G a = {{ {} }}\n", lines(500, |i| format!("f{i}: a, ")))
                    + &lines(100, |i| format!("type A{i} = {{}}\ntype B{i} = G A{i}\n")),
            ),
            ("character sets", format!("chars c = {}\ntype T = Int", "\"a\" | ".repeat(70_000) + "\"a\"")),
            ("copies of a pattern", format!("pattern p = ({} \"a\")*200\ntype T = Int", "\"\" ".repeat(500))),
            ("positions", one_of(400) + "\ntype T = Int"),
            // Arguments that nothing needs.
            ("an expression", "fn f(a) = 1 < 2\n".to_owned() + &rule(&format!("f({} 1)", "1 + ".repeat(20_000)))),
            (
                "calls",
                "fn f(a) = 1 < 2\nfn g(a) = a + 1\n".to_owned()
                    + &rule(&format!("f({} 1)", lines(5_000, |i| format!("g({i}) + ")))),
            ),
            ("examples", rule("s == \"x\"") + &"  ok T(\"x\")\n".repeat(70_000)),
        ];
        for (name, text) in shapes {
            assert_eq!(code(&text, 0), Some("step-budget"), "{name}");
            assert_eq!(code(&text, STEPS), None, "{name}");
        }
    }

    /// The shapes with the most steps for their text and cost take less than half of what they may.
    #[test]
    fn no_schema_that_loads_exceeds_the_meter() {
        let empty = lines(95, |i| format!("{{c{i}: \"{}\"?}} \"{}\"? ", letter(2 * i), letter(2 * i + 1)));
        let shapes = [
            lines(20, |i| rule(&format!("s is {empty}")).replace('T', &format!("T{i}"))),
            one_of(1_500),
            // A set of many runs, read by one position in each of many patterns.
            format!("chars c = {}\"a\"\n", lines(2_000, |i| format!("\"{}\" | ", letter(2 * i))))
                + &lines(200, |i| format!("pattern p{i} = c\n")),
            "pattern p = (\"a\" | \"b\")*1300 \"a\"".to_owned(),
        ];
        for text in shapes {
            assert_eq!(code(&(text + "\ntype U = Int"), STEPS / 2), None);
        }
    }
}
