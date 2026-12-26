//! Reading the files imports name (spec §13.3), the same for every package
//! manager: a [`Locator`] says where a package is, and the rules here say
//! whether it may be read. Resolution happens when a schema is loaded, never
//! while data is parsed, and never over the network (§9.2).
//!
//! Every file a build reads (the entry file, the files of relative imports,
//! a package's `package.haus`, `schema.haus` and `package.json`) is a regular
//! file, opened by its real path or in a real directory without following a
//! link at its last name (`O_NOFOLLOW`), without blocking (`O_NONBLOCK`, so
//! that a FIFO can't block the open) and without becoming a controlling
//! terminal (`O_NOCTTY`). Its type, size, device and inode are checked on
//! the opened file against what `lstat` saw, and it is read from that file,
//! so the file checked is the file read (spec §13.3, "Files read").
//! On Windows files are opened with `FILE_FLAG_OPEN_REPARSE_POINT` (the
//! link itself, not its target), after a `symlink_metadata` check, and the
//! type is checked on the handle; without a stable way to compare the two
//! files' identities (`MetadataExt::file_index` and `volume_serial_number`
//! are unstable), the size, creation time and last write time stand in for
//! them, so a regular file replaced by another with all three the same,
//! between that check and the open, is not told apart.
//!
//! The names a build looks up itself (`package.haus`, `schema.haus`,
//! `package.json`) and every name of a relative import's path match only an
//! entry their directory lists with that spelling, also on file systems that
//! ignore case; a directory that can't be listed lists nothing (spec §13.3,
//! "Spelling").
//!
//! Only the entry file and the `root` option are resolved to real paths
//! (`canonicalize`), once, at the start, and package directories, which may
//! be links. A relative import follows no link: it is walked down name by
//! name from the importing file's real directory, each name listed with
//! that spelling and none a symbolic link (`symlink_metadata`), so the path
//! reached is a real path and its root check is on the text. On Unix the
//! walk is made on handles (spec §13.3, packages.files.walk-by-handle): each
//! directory is opened in the one before it with `O_DIRECTORY | O_NOFOLLOW`
//! and listed through that handle, and the file is opened in the last one,
//! so a directory swapped for a link after it was checked is never
//! followed. On Windows the walk is by path, each name checked for a reparse
//! point: a directory swapped for a link between the walk and the open can
//! still be followed there (the file opened is still a regular file).

use crate::locator::{Locator, duplicate};
use crate::packages::{MANIFEST, MAX_MANIFEST, Manifest, OFFICIAL, SCHEMA, has_manifest, is_semver};
use crate::sources::PackageText;
use crate::{Error, Result, quote, quote_module, shown};
use haus::ErrorCode;
use haus::json::Json;
use std::collections::{HashMap, HashSet};
use std::ffi::{OsStr, OsString};
use std::fs::{self, Metadata, OpenOptions};
use std::io::{self, ErrorKind, Read};
use std::path::{Component, Path, PathBuf};
use std::rc::Rc;

/// A schema file's extension, always added to relative imports.
pub(crate) const EXTENSION: &str = ".schema.haus";
/// The largest schema file and `package.json`, in bytes (1 MiB).
pub const MAX_FILE: u64 = 1024 * 1024;
/// The most bytes the texts of one build have together (16 MiB): its schema
/// files, manifests and `package.json` files, read or given as values.
pub const MAX_TEXTS: u64 = 16 * 1024 * 1024;
/// The most entries of the directories that one build lists, together.
pub const MAX_ENTRIES: usize = 1024 * 1024;
/// The most schema files a schema reaches, the root file and those of
/// packages included; the standard modules, which are built in, are none.
pub const MAX_FILES: usize = 256;

/// Which file is read, and so how (spec §13.3, "Files and limits").
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(crate) enum Kind {
    /// A package's `package.haus`: at most 64 KiB, its name spelled exactly.
    Manifest,
    /// A package's `schema.haus`: at most 1 MiB, its name spelled exactly.
    PackageSchema,
    /// A package's `package.json`: at most 1 MiB, its name spelled exactly.
    PackageJson,
    /// A schema file outside packages, read at its real path: at most 1 MiB.
    Schema,
}

impl Kind {
    fn limit(self) -> u64 {
        match self {
            Kind::Manifest => MAX_MANIFEST,
            _ => MAX_FILE,
        }
    }

    /// Whether its name is one the build looks up itself, which its
    /// directory must list with that spelling (spec §13.3, "Spelling").
    fn named(self) -> bool {
        self != Kind::Schema
    }

    /// Whether it is one of the schema files, which [`MAX_FILES`] limits.
    fn is_schema(self) -> bool {
        matches!(self, Kind::Schema | Kind::PackageSchema)
    }
}

/// A file opened and read, or why it wasn't.
#[doc(hidden)]
#[derive(Debug, Clone)]
pub enum Opened {
    /// Not there, or not listed by its directory with that spelling.
    Missing,
    /// A symbolic link, a directory, a FIFO, …: not read.
    NotRegular,
    /// Its size: more than the limit, so not read.
    TooLarge(u64),
    /// Over what the build may read together, so not read.
    TooMany(Together),
    Failed(String),
    Read(Rc<[u8]>),
}

/// What the files of a build may not have more of together (spec §13.3, "Files and limits").
#[doc(hidden)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Together {
    /// More than [`MAX_TEXTS`] bytes, with this file's, so many.
    Texts(u64),
    /// More than [`MAX_ENTRIES`] entries in the directories listed.
    Entries,
    /// More than [`MAX_FILES`] schema files.
    Files,
}

impl Together {
    pub(crate) fn error(self) -> Error {
        let reason = match self {
            Together::Files => format!("more than {MAX_FILES} schema files are imported"),
            Together::Texts(_) => format!("the files of the build have more than {MAX_TEXTS} bytes together"),
            Together::Entries => format!("the directories to look names up in have more than {MAX_ENTRIES} entries"),
        };
        Error::new(ErrorCode::TooManyFiles, reason)
    }
}

/// Opens the file at `path` as `kind` says and reads it: a regular file,
/// within the limit, checked on the opened file.
pub(crate) fn open(path: &Path, kind: Kind) -> Opened {
    match unlisted(path, kind, listed) {
        true => Opened::Missing,
        false => read(path, kind.limit(), u64::MAX),
    }
}

/// Whether `path` is a name the build looks up itself (`kind`) that its
/// directory doesn't list with that spelling.
fn unlisted(path: &Path, kind: Kind, listed: impl FnOnce(&Path, &OsStr) -> bool) -> bool {
    kind.named() && !path.parent().zip(path.file_name()).is_some_and(|(dir, name)| listed(dir, name))
}

/// Whether the directory `dir` lists `name`, byte for byte. A directory
/// that can't be listed lists nothing: it can't show how a name is spelled
/// (spec §13.3, "Spelling").
pub(crate) fn listed(dir: &Path, name: &OsStr) -> bool {
    fs::read_dir(dir).is_ok_and(|entries| entries.filter_map(|e| e.ok()).any(|e| e.file_name() == name))
}

/// The most any file is read to: [`FileCache`] reads each file once, to the
/// largest limit, and checks each use's own limit on what it read.
const MAX_READ: u64 = if MAX_FILE > MAX_MANIFEST { MAX_FILE } else { MAX_MANIFEST };

/// The file at `path`, read as a build reads its files (spec §13.3, "Files
/// read"): a regular file of at most `limit` bytes, never through a link at
/// its last name, never blocking. For the command line, whose other files
/// are read by the same rules.
#[doc(hidden)]
pub fn read_regular(path: &Path, limit: u64) -> Opened {
    read(path, limit, u64::MAX)
}

/// [`read_regular`], opened only: for a file without a limit.
#[doc(hidden)]
pub fn open_regular(path: &Path) -> io::Result<fs::File> {
    opened(path).map_err(|why| match why {
        Opened::Missing => io::Error::from(ErrorKind::NotFound),
        Opened::Failed(e) => io::Error::other(e),
        _ => io::Error::other("not a regular file"),
    })
}

/// Opens the file at `path` without following a link at its last name, and
/// reads it: a regular file of at most `limit` bytes, the same file `lstat`
/// saw, checked on the opened file (spec §13.3, "Files read"); `left` are
/// the bytes the build may still read.
fn read(path: &Path, limit: u64, left: u64) -> Opened {
    opened(path).map_or_else(|why| why, |file| read_opened(file, limit, left))
}

/// Opens the file at `path` as [`read`] does; or why it isn't.
fn opened(path: &Path) -> Result<fs::File, Opened> {
    #[cfg(test)]
    tests::OPENED.with(|o| o.borrow_mut().push(path.to_owned()));
    let before = match fs::symlink_metadata(path) {
        Ok(m) if m.is_file() => m,
        // A link, a directory, a FIFO, a device: never opened.
        Ok(_) => return Err(Opened::NotRegular),
        Err(e) if e.kind() == ErrorKind::NotFound => return Err(Opened::Missing),
        Err(e) => return Err(Opened::Failed(e.to_string())),
    };
    match options().open(path) {
        Ok(file) => regular(file, |meta| same_file(&before, meta)),
        // Replaced by a link (ELOOP) or by something else since the check, …
        Err(e) => Err(match fs::symlink_metadata(path) {
            Ok(m) if !m.is_file() => Opened::NotRegular,
            _ if e.kind() == ErrorKind::NotFound => Opened::Missing,
            _ => Opened::Failed(e.to_string()),
        }),
    }
}

/// The file opened, `file`, if it is a regular file, the one checked before
/// (`same`, on its metadata).
fn regular(file: fs::File, same: impl FnOnce(&Metadata) -> bool) -> Result<fs::File, Opened> {
    match file.metadata() {
        Ok(meta) if meta.is_file() && same(&meta) => Ok(file),
        Ok(_) => Err(Opened::NotRegular),
        Err(e) => Err(Opened::Failed(e.to_string())),
    }
}

/// Reads the regular file opened, `file`, of at most `limit` bytes, and of
/// at most `left`, those the build may still read.
fn read_opened(file: fs::File, limit: u64, left: u64) -> Opened {
    let over = |size: u64| match size {
        n if n > limit => Some(Opened::TooLarge(n)),
        n if n > left => Some(Opened::TooMany(Together::Texts(n))),
        _ => None,
    };
    let meta = match file.metadata() {
        Ok(meta) => meta,
        Err(e) => return Opened::Failed(e.to_string()),
    };
    if let Some(over) = over(meta.len()) {
        return over;
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    // It may have grown since.
    match file.take(limit.min(left).saturating_add(1)).read_to_end(&mut bytes) {
        Ok(_) => over(bytes.len() as u64).unwrap_or_else(|| Opened::Read(bytes.into())),
        Err(e) => Opened::Failed(e.to_string()),
    }
}

/// Whether the file opened (`after`) is the one checked before (`before`):
/// the same device and inode.
#[cfg(unix)]
fn same_file(before: &Metadata, after: &Metadata) -> bool {
    use std::os::unix::fs::MetadataExt;
    before.dev() == after.dev() && before.ino() == after.ino()
}

/// Whether the file opened (`after`) is the one checked before (`before`).
/// The volume serial number and file index that identify a file on Windows
/// (`MetadataExt::volume_serial_number`, `file_index`) are unstable in Rust's
/// standard library, and this crate takes no dependency to reach
/// `GetFileInformationByHandle`: so the same size, creation time and last
/// write time stand in for them. A different file with all three the same,
/// swapped in between the check and the open, is not told apart (it is still
/// a regular file, checked on the handle, and not a link).
#[cfg(windows)]
fn same_file(before: &Metadata, after: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    before.file_size() == after.file_size()
        && before.creation_time() == after.creation_time()
        && before.last_write_time() == after.last_write_time()
}

/// Whether the file opened (`after`) is the one checked before (`before`):
/// with no file identity on this platform, the same size.
#[cfg(not(any(unix, windows)))]
fn same_file(before: &Metadata, after: &Metadata) -> bool {
    before.len() == after.len()
}

#[cfg(unix)]
fn options() -> OpenOptions {
    use std::os::unix::fs::OpenOptionsExt;
    let mut options = OpenOptions::new();
    options.read(true).custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_NOCTTY);
    options
}

#[cfg(windows)]
fn options() -> OpenOptions {
    use std::os::windows::fs::OpenOptionsExt;
    /// The link itself, not what it links to.
    const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
    let mut options = OpenOptions::new();
    options.read(true).custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    options
}

#[cfg(not(any(unix, windows)))]
fn options() -> OpenOptions {
    let mut options = OpenOptions::new();
    options.read(true);
    options
}

/// What a file read for one use is for another, `kind`: too large if it is
/// larger than that use allows.
fn within(opened: Opened, kind: Kind) -> Opened {
    match opened {
        Opened::Read(bytes) if bytes.len() as u64 > kind.limit() => Opened::TooLarge(bytes.len() as u64),
        Opened::TooMany(Together::Texts(n)) if n > kind.limit() => Opened::TooLarge(n),
        opened => opened,
    }
}

/// The files one schema reads, each once (spec §13.3), by real path: every
/// use of a file sees the same bytes. Each use still gets its own checks: a
/// package's files are spelled exactly, and each kind of file has its own
/// size limit. [`Schema::load`](crate::Schema::load) makes one for each
/// schema, with the build's root, which messages show paths relative to; a
/// [`Locator`] reads `package.json` files through it.
///
/// What an import names is looked up once too, and each directory is listed
/// once: a schema may import from one file thousands of times, next to
/// thousands of other files.
///
/// What it reads together is limited, checked before it is read (spec
/// §13.3, "Files and limits"): [`MAX_TEXTS`] bytes, the texts given as
/// values included, and [`MAX_ENTRIES`] entries of directories.
#[derive(Debug, Default)]
pub struct FileCache {
    left: Left,
    /// The schema has [`MAX_FILES`] files: one that wasn't read yet is not
    /// opened (spec §13.3, packages.relative.check-order).
    full: bool,
    /// The texts given as values that are counted, by the path they are known by.
    given: HashSet<PathBuf>,
    /// By real path; a file that isn't there by the path it was looked for at.
    opened: HashMap<PathBuf, Opened>,
    /// The `package.json` files parsed, by real path: `null` if not valid JSON.
    json: HashMap<PathBuf, Rc<Json>>,
    /// The names of the directories listed.
    listings: HashMap<DirId, Rc<Names>>,
    /// What imports name, by where they are looked up from and the module as written.
    resolved: HashMap<(Option<PathBuf>, String), Source>,
    /// The real path of the build's root (spec §13.3, "The root"), if known.
    root: Option<PathBuf>,
}

/// What a build may still read.
#[derive(Debug)]
struct Left {
    texts: u64,
    entries: usize,
}

impl Default for Left {
    fn default() -> Left {
        Left { texts: MAX_TEXTS, entries: MAX_ENTRIES }
    }
}

/// The names a directory lists.
type Names = HashSet<OsString>;

/// Which directory a listing is of: on Unix the device and inode of the
/// handle it was read through, so that a directory put in another's place is
/// never taken for it.
#[cfg(unix)]
type DirId = (u64, u64);
#[cfg(not(unix))]
type DirId = PathBuf;

impl FileCache {
    pub fn new() -> FileCache {
        FileCache::default()
    }

    /// The real path of the build's root, if known.
    pub(crate) fn root(&self) -> Option<&Path> {
        self.root.as_deref()
    }

    pub(crate) fn set_root(&mut self, root: PathBuf) {
        self.root = Some(root);
    }

    /// Says that the schema has `files` files, before the next is looked for.
    pub(crate) fn set_files(&mut self, files: usize) {
        self.full = files >= MAX_FILES;
    }

    /// For reading the package in `dir` (a real path) before a build has a
    /// root: messages show paths relative to the directory above it
    /// (`orders/package.haus`, see [`given`]).
    pub(crate) fn set_package(&mut self, dir: &Path) {
        self.root = dir.parent().map(Path::to_owned);
    }

    /// A path, for a message: relative to the build's root if it is known
    /// (`common.schema.haus`, `../vendor/x`), so that messages don't show
    /// the directories above it (spec §13.3, "The root").
    pub(crate) fn shown(&self, path: &Path) -> String {
        match &self.root {
            Some(root) if path.is_absolute() => shown(&relative(root, path)),
            _ => shown(path),
        }
    }

    /// What the import `module` names, looked up from `from`: found by
    /// `find` the first time, with every check, and the same after that.
    pub(crate) fn once(
        &mut self,
        from: Option<&Path>,
        module: &str,
        find: impl FnOnce(&mut FileCache) -> Result<Source>,
    ) -> Result<Source> {
        let key = (from.map(Path::to_owned), module.to_owned());
        if let Some(source) = self.resolved.get(&key) {
            return Ok(source.clone());
        }
        let source = find(self)?;
        self.resolved.insert(key, source.clone());
        Ok(source)
    }

    /// The names the directory at `dir` lists; None if it can't be listed, or
    /// not to the end. An error when the build has listed too many entries.
    #[cfg(unix)]
    fn list(&mut self, dir: &Path) -> Result<Option<Rc<Names>>, Together> {
        match handle::open_dir(dir) {
            Ok(dir) => handle::list(&dir, self),
            Err(_) => Ok(None),
        }
    }

    /// The names the directory at `dir` lists; None if it can't be listed, or
    /// not to the end. An error when the build has listed too many entries.
    #[cfg(not(unix))]
    fn list(&mut self, dir: &Path) -> Result<Option<Rc<Names>>, Together> {
        if let Some(names) = self.listings.get(dir) {
            return Ok(Some(names.clone()));
        }
        let Ok(entries) = fs::read_dir(dir) else { return Ok(None) };
        let read: Option<Names> = entries.take(self.left.entries + 1).map(|e| Some(e.ok()?.file_name())).collect();
        read.map(|names| self.keep_names(dir.to_owned(), names)).transpose()
    }

    /// Keeps the names that the directory `id` lists, read at most to one
    /// more than the build may still list.
    fn keep_names(&mut self, id: DirId, names: Names) -> Result<Rc<Names>, Together> {
        self.left.entries = self.left.entries.checked_sub(names.len()).ok_or(Together::Entries)?;
        let names = Rc::new(names);
        self.listings.insert(id, names.clone());
        Ok(names)
    }

    /// Whether the directory `dir` lists `name`, byte for byte ([`listed`]).
    fn lists(&mut self, dir: &Path, name: &OsStr) -> Result<bool, Together> {
        Ok(self.list(dir)?.is_some_and(|names| names.contains(name)))
    }

    /// [`has_manifest`], the directory listed once for the build.
    pub(crate) fn has_manifest(&mut self, dir: &Path) -> Result<bool> {
        match dir.join(MANIFEST).symlink_metadata().and_then(|_| dir.canonicalize()) {
            Ok(real) => self.lists(&real, MANIFEST.as_ref()).map_err(Together::error),
            Err(_) => Ok(false),
        }
    }

    /// Counts a text given as a value, `bytes` long and known by `path`, once.
    pub(crate) fn count_given(&mut self, path: &Path, bytes: usize) -> Result<()> {
        if self.given.insert(path.to_owned()) {
            let bytes = bytes as u64;
            self.left.texts = self.left.texts.checked_sub(bytes).ok_or_else(|| Together::Texts(bytes).error())?;
        }
        Ok(())
    }

    /// Keeps what was read of the file at `path`, and counts it.
    fn keep(&mut self, path: PathBuf, opened: &Opened) {
        if let Opened::Read(bytes) = opened {
            self.left.texts = self.left.texts.saturating_sub(bytes.len() as u64);
        }
        self.opened.insert(path, opened.clone());
    }

    pub(crate) fn open(&mut self, path: &Path, kind: Kind) -> Opened {
        self.opened_at(path, kind).1
    }

    /// The file at `path`, read as `kind` says, and the path it is cached by.
    fn opened_at(&mut self, path: &Path, kind: Kind) -> (PathBuf, Opened) {
        let mut over = None;
        let lists = |dir: &Path, name: &OsStr| {
            self.lists(dir, name).unwrap_or_else(|together| {
                over = Some(together);
                false
            })
        };
        if unlisted(path, kind, lists) {
            return (path.to_owned(), over.map_or(Opened::Missing, Opened::TooMany));
        }
        let key = path.canonicalize().unwrap_or_else(|_| path.to_owned());
        if self.full && kind.is_schema() && !self.opened.contains_key(&key) {
            return (key, Opened::TooMany(Together::Files));
        }
        // Never through a link at its last name (checked again on the opened file).
        match fs::symlink_metadata(path) {
            Ok(m) if !m.is_file() => return (path.to_owned(), Opened::NotRegular),
            Err(e) if e.kind() == ErrorKind::NotFound => return (path.to_owned(), Opened::Missing),
            _ => {}
        }
        let opened = match self.opened.get(&key) {
            Some(opened) => opened.clone(),
            None => {
                let opened = read(path, MAX_READ, self.left.texts);
                self.keep(key.clone(), &opened);
                opened
            }
        };
        (key, within(opened, kind))
    }

    /// A package's `package.json`: None if there is none, JSON `null` if it
    /// isn't valid JSON (it declares nothing and gives no version).
    pub(crate) fn package_json(&mut self, path: &Path) -> Result<Option<Rc<Json>>> {
        let (key, opened) = self.opened_at(path, Kind::PackageJson);
        match opened {
            Opened::Missing => Ok(None),
            Opened::NotRegular => {
                let reason = format!("{} is a symbolic link or not a regular file; it is not read", self.shown(path));
                Err(Error::new(ErrorCode::PackagePath, reason))
            }
            Opened::TooLarge(size) => Err(too_large(&self.shown(path), size)),
            Opened::TooMany(together) => Err(together.error()),
            Opened::Failed(e) => Err(not_found(format!("{}: {e}", self.shown(path)))),
            Opened::Read(bytes) => {
                let json = self.json.entry(key).or_insert_with(|| {
                    let json = std::str::from_utf8(&bytes).ok().and_then(|text| haus::json::parse(text).ok());
                    Rc::new(json.unwrap_or(Json::Null))
                });
                Ok(Some(json.clone()))
            }
        }
    }

    /// The bytes of the manifest and the schema of the package in `dir` (a
    /// real path); None if one can't be read.
    pub(crate) fn package_bytes(&mut self, dir: &Path) -> Result<Option<[Rc<[u8]>; 2]>> {
        let mut read = |name: &str, kind: Kind| match self.open(&dir.join(name), kind) {
            Opened::Read(bytes) => Ok(Some(bytes)),
            Opened::TooMany(together) => Err(together.error()),
            _ => Ok(None),
        };
        let manifest = read(MANIFEST, Kind::Manifest)?;
        let schema = read(SCHEMA, Kind::PackageSchema)?;
        Ok(manifest.zip(schema).map(|(m, s)| [m, s]))
    }

    /// The manifest of the package in `dir` (a real path), and its text.
    pub(crate) fn manifest(&mut self, dir: &Path) -> Result<(Manifest, String)> {
        let opened = self.open(&dir.join(MANIFEST), Kind::Manifest);
        manifest(&self.shown(dir), opened)
    }

    /// A schema file's text: a package's `schema.haus`, or a file outside
    /// packages at its real path. `missing` says why a missing one is missing.
    pub(crate) fn schema(&mut self, path: &Path, kind: Kind, missing: impl FnOnce() -> String) -> Result<Rc<str>> {
        let opened = self.open(path, kind);
        self.schema_text(path, kind, opened, missing)
    }

    /// The text of the file of a relative import at `path` (a real path),
    /// which [`handle::walk`] reached as `last`: opened in its directory's
    /// handle and read, unless the file was read already.
    #[cfg(unix)]
    fn schema_walked(&mut self, path: &Path, last: handle::Last, missing: impl FnOnce() -> String) -> Result<Rc<str>> {
        let opened = match self.opened.get(path) {
            Some(opened) => opened.clone(),
            None if self.full => Opened::TooMany(Together::Files),
            None => {
                let opened = last.read(path, MAX_READ, self.left.texts);
                if matches!(opened, Opened::Read(_)) {
                    self.keep(path.to_owned(), &opened);
                }
                opened
            }
        };
        self.schema_text(path, Kind::Schema, within(opened, Kind::Schema), missing)
    }

    /// A schema file's text, from the file at `path` opened as `opened`.
    fn schema_text(
        &self,
        path: &Path,
        kind: Kind,
        opened: Opened,
        missing: impl FnOnce() -> String,
    ) -> Result<Rc<str>> {
        match opened {
            Opened::Read(bytes) => std::str::from_utf8(&bytes)
                .map(Rc::from)
                .map_err(|_| Error::new(ErrorCode::InvalidUtf8, format!("{} is not UTF-8 text", self.shown(path)))),
            Opened::Missing => Err(not_found(missing())),
            Opened::NotRegular if kind == Kind::PackageSchema => {
                let reason = format!("{} is a symbolic link or not a regular file; it is not read", self.shown(path));
                Err(Error::new(ErrorCode::PackagePath, reason))
            }
            Opened::NotRegular => Err(not_found(format!("{} is not a regular file; it is not read", self.shown(path)))),
            Opened::TooLarge(size) => Err(too_large(&self.shown(path), size)),
            Opened::TooMany(together) => Err(together.error()),
            Opened::Failed(e) => Err(not_found(format!("{}: {e}", self.shown(path)))),
        }
    }
}

/// A directory given to a build before it has a root, for a message:
/// relative to the directory above it, never absolute (spec §13.3,
/// packages.root.relative-messages).
pub(crate) fn given(dir: &Path) -> PathBuf {
    dir.file_name().map_or_else(|| dir.to_owned(), PathBuf::from)
}

/// [`given`], as shown.
pub(crate) fn shown_given(dir: &Path) -> String {
    shown(&given(dir))
}

/// `path` relative to the directory `base` (both absolute): `x`,
/// `sub/x`, `../vendor/x`, or `.` for `base` itself.
pub(crate) fn relative(base: &Path, path: &Path) -> PathBuf {
    let (base, path): (Vec<Component>, Vec<Component>) = (base.components().collect(), path.components().collect());
    let common = base.iter().zip(&path).take_while(|(a, b)| a == b).count();
    let up = (common..base.len()).map(|_| Component::ParentDir);
    let relative: PathBuf = up.chain(path[common..].iter().copied()).collect();
    match relative.as_os_str().is_empty() {
        true => PathBuf::from("."),
        false => relative,
    }
}

/// The manifest `package.haus` of the directory shown as `shown_dir`, opened: checked (spec §13.3).
pub(crate) fn manifest(shown_dir: &str, opened: Opened) -> Result<(Manifest, String)> {
    let path = PathBuf::from(format!("{}{MANIFEST}", with_separator(shown_dir)));
    let invalid = |reason: String| Error::at(&path, ErrorCode::PackageManifest, reason);
    match opened {
        Opened::Read(bytes) => {
            let text = String::from_utf8(bytes.to_vec()).map_err(|_| invalid("the manifest is not UTF-8".into()))?;
            let manifest = Manifest::parse(&text).map_err(invalid)?;
            Ok((manifest, text))
        }
        Opened::Missing => Err(not_found(format!("{shown_dir} is not a schema package: it has no {MANIFEST}"))),
        Opened::NotRegular => {
            let reason = format!(
                "the manifest {}{MANIFEST} is a symbolic link or not a regular file; it is not read",
                with_separator(shown_dir)
            );
            Err(Error::new(ErrorCode::PackagePath, reason))
        }
        Opened::TooLarge(size) => Err(invalid(format!("the manifest has {size} bytes, more than 64 KiB"))),
        Opened::TooMany(together) => Err(together.error()),
        Opened::Failed(e) => Err(Error::at(&path, ErrorCode::ImportNotFound, e)),
    }
}

/// A directory as shown, with a separator after it, to put a name after.
fn with_separator(dir: &str) -> String {
    match dir.ends_with(std::path::MAIN_SEPARATOR) {
        true => dir.to_owned(),
        false => format!("{dir}{}", std::path::MAIN_SEPARATOR),
    }
}

/// A schema file an import names, read.
#[derive(Debug, Clone)]
pub(crate) struct Source {
    /// Its real path: two imports reach the same file when it is the same.
    pub path: PathBuf,
    pub text: Rc<str>,
    /// The package, for a package's `schema.haus`.
    pub package: Option<Rc<Found>>,
}

/// A package, with its manifest checked.
#[derive(Debug, Clone)]
pub(crate) struct Found {
    pub manifest: Manifest,
    /// Its directory's real path.
    pub dir: PathBuf,
    /// The manifest's text: copies of a package have the same.
    pub manifest_text: String,
}

/// The package `name` for the file at `from` (a real path), found by
/// `packages` (which checks that `from` declares it, `undeclared-package`)
/// and checked: the manifest (`package-manifest`) and its name
/// (`import-not-found`), its version (`package-version`), its files
/// (`package-path`, `file-too-large`), and that a package found in a folder
/// that the package manager has too is the same (`duplicate-package`).
pub(crate) fn package(
    packages: &dyn Locator,
    name: &str,
    from: Option<&Path>,
    files: &mut FileCache,
) -> Result<Source> {
    files.once(from, name, |files| locate(packages, name, from, files))
}

/// [`package`], looked up.
fn locate(packages: &dyn Locator, name: &str, from: Option<&Path>, files: &mut FileCache) -> Result<Source> {
    let location = packages.locate_in(name, from, files)?;
    if let Some(value) = &location.value {
        return value_package(&location.dir, name, value, files);
    }
    let source = open_package(&location.dir, name, location.version.as_deref(), files)?;
    if let Some(copy) = &location.same_as {
        let other = open_package(copy, name, None, files)?;
        let (a, b) = (source.package.as_ref().expect("a package"), other.package.as_ref().expect("a package"));
        if a.dir != b.dir && (a.manifest_text != b.manifest_text || source.text != other.text) {
            return Err(duplicate((&a.manifest, &files.shown(&a.dir)), (&b.manifest, &files.shown(&b.dir))));
        }
    }
    Ok(source)
}

/// The package given as the value `value`, known by `dir`: nothing is read,
/// but its texts count, unless they are built in.
fn value_package(dir: &Path, name: &str, value: &PackageText, files: &mut FileCache) -> Result<Source> {
    if !OFFICIAL.iter().any(|(_, manifest, schema)| *manifest == value.manifest && *schema == value.schema) {
        files.count_given(dir, value.manifest.len() + value.schema.len())?;
    }
    let manifest = Manifest::parse(&value.manifest).map_err(|reason| Error::new(ErrorCode::PackageManifest, reason))?;
    if manifest.name != name {
        return Err(not_found(format!(
            "the package given names itself {}, not {}",
            quote(&manifest.name),
            quote(name)
        )));
    }
    let found = Found { manifest, dir: dir.to_owned(), manifest_text: value.manifest.clone() };
    Ok(Source { path: dir.join(SCHEMA), text: value.schema.as_str().into(), package: Some(Rc::new(found)) })
}

/// The package in `dir`, which must be called `name`, with `version` from its package manager.
fn open_package(dir: &Path, name: &str, version: Option<&str>, files: &mut FileCache) -> Result<Source> {
    let dir = dir.canonicalize().map_err(|e| not_found(format!("{}: {e}", files.shown(dir))))?;
    let (manifest, manifest_text) = files.manifest(&dir)?;
    if manifest.name != name {
        let reason = format!(
            "{} names the package {}, not {}",
            files.shown(&dir.join(MANIFEST)),
            quote(&manifest.name),
            quote(name)
        );
        return Err(not_found(reason));
    }
    if let Some(version) = version.filter(|v| *v != manifest.version) {
        let (name, says) = (quote(name), quote(&manifest.version));
        let reason = match is_semver(version) {
            true => format!(
                "the package.haus of {name} says version {says}, its package manager {} ({})",
                quote(version),
                files.shown(&dir)
            ),
            false => format!(
                "the package.haus of {name} says version {says}, and the version its package manager gives \
                 isn't a semantic version ({})",
                files.shown(&dir)
            ),
        };
        return Err(Error::new(ErrorCode::PackageVersion, reason));
    }
    let path = dir.join(SCHEMA);
    let shown_dir = files.shown(&dir);
    let text = files.schema(&path, Kind::PackageSchema, || {
        format!("{} has no {SCHEMA} next to its manifest ({shown_dir})", quote(name))
    })?;
    Ok(Source { path, text, package: Some(Rc::new(Found { manifest, dir, manifest_text })) })
}

/// The file `module` (`./common`, `../shared/money`, a path of grammar
/// `path`, checked when the importing file was parsed) imports, next to the
/// file at `from` (a real path; None for a schema given as text, which
/// imports no files), checked in the order of spec §13.3 ("Resolution"):
///
/// - a package imports no files (`package-path`): `package` is the name of
///   the package whose `schema.haus` the importing file was read as, if it
///   was (what is above it on the disk doesn't matter: an application's file
///   may sit in a package's directory);
/// - its `..` names don't go above the build's root (`import-outside-root`),
///   checked on the text, before anything is looked at;
/// - the walk down its names from the importing file's real directory: each
///   name listed by its directory with that spelling, and none a symbolic
///   link, checked without following it (`import-not-found`; nothing behind
///   a link is looked at); so the path reached has no links, and is inside
///   the root;
/// - the directories from the file's up to the root, the root included,
///   aren't a package's (`package-path`), and can be listed to check that
///   (`import-not-found`);
/// - a file that wasn't read yet is within [`MAX_FILES`] (`too-many-files`);
/// - it is a regular file (`import-not-found`), within its limit
///   (`file-too-large`) and that of all the build's files (`too-many-files`).
///
/// A file rejected by these checks is not read.
pub(crate) fn file(module: &str, from: Option<&Path>, package: Option<&str>, files: &mut FileCache) -> Result<Source> {
    let Some(from) = from else {
        let reason = "a schema read from text imports no files (load it from its file)";
        return Err(Error::new(ErrorCode::ImportUnavailable, reason));
    };
    // A package is one file: its schema imports other packages by name (spec §13.3).
    if let Some(name) = package {
        let reason = format!("the schema of {} can't import files, only packages by name", quote(name));
        return Err(Error::new(ErrorCode::PackagePath, reason));
    }
    files.once(from.parent(), module, |files| walk_to(module, from, files))
}

/// [`file`], looked up: every check but whether the importing file, at
/// `from`, may import files.
fn walk_to(module: &str, from: &Path, files: &mut FileCache) -> Result<Source> {
    // `..` only at the start (grammar `path`): from the real directory of the
    // importing file, going up is the same on the text and on the file system.
    let names: Vec<&str> = module.split('/').filter(|n| *n != ".").collect();
    let up = names.iter().take_while(|n| **n == "..").count();
    let start = from.parent().and_then(|dir| dir.ancestors().nth(up));
    let root = files.root().map(Path::to_owned);
    let above = match (&root, start) {
        (Some(root), Some(start)) => !start.starts_with(root),
        (Some(_), None) => true,
        (None, _) => false,
    };
    if above {
        // The path it resolves to from the root, on the text (spec §13.3, packages.root.import-in-messages).
        let target = format!("{}{EXTENSION}", names[up..].join("/"));
        let path = match (&root, start) {
            (Some(root), Some(start)) => shown(&relative(root, start).join(&target)),
            _ => quote_module(module),
        };
        let reason = format!("{path} is above the build's root; nothing there is looked at");
        return Err(Error::new(ErrorCode::ImportOutsideRoot, reason).with_hint(ROOT_HINT));
    }
    let Some(start) = start else {
        return Err(not_found(format!("file not found: {}", quote_module(module))));
    };
    let mut down: Vec<String> = names[up..].iter().map(|n| (*n).to_owned()).collect();
    if let Some(last) = down.last_mut() {
        last.push_str(EXTENSION);
    }
    // Walked by handle: each directory opened in the one before it, and the
    // file in the last one (spec §13.3, packages.files.walk-by-handle).
    #[cfg(unix)]
    let (path, last) = handle::walk(start, &down, files)?;
    #[cfg(not(unix))]
    let path = walk(start, &down, files)?;
    // An application's file doesn't reach into a package: it imports the package by name.
    in_package(&path, root.as_deref(), files)?;
    let shown_path = files.shown(&path);
    let missing = || format!("file not found: {shown_path}");
    #[cfg(unix)]
    let text = files.schema_walked(&path, last, missing)?;
    #[cfg(not(unix))]
    let text = files.schema(&path, Kind::Schema, missing)?;
    Ok(Source { text, path, package: None })
}

/// The hint for `import-outside-root`.
const ROOT_HINT: &str = "Give the build a root option that contains both files (the directory of the schema file \
                         it starts from is the root by default), or import a schema package by its name.";

/// The messages of the walk down a relative import's names: `wanted` is the
/// path it was walking to.
mod walked {
    use super::{FileCache, not_found, quote};
    use crate::Error;
    use std::path::Path;

    /// The directory `at` on the way can't be listed.
    pub(super) fn unlistable(files: &FileCache, wanted: &Path, at: &Path) -> Error {
        not_found(format!(
            "file not found: {} ({} can't be listed, so how the name in it is spelled can't be checked)",
            files.shown(wanted),
            files.shown(at)
        ))
    }

    /// The directory doesn't list `name` with that spelling.
    pub(super) fn unspelled(files: &FileCache, wanted: &Path, name: &str) -> Error {
        not_found(format!(
            "file not found: {} (no {} in its directory: names are spelled as the directory lists them)",
            files.shown(wanted),
            quote(name)
        ))
    }

    pub(super) fn link(name: &str) -> Error {
        not_found(format!(
            "{} is a symbolic link: a relative import follows no link, and nothing behind it is read",
            quote(name)
        ))
    }

    pub(super) fn not_dir(files: &FileCache, wanted: &Path, name: &str) -> Error {
        not_found(format!("file not found: {} ({} is not a directory)", files.shown(wanted), quote(name)))
    }

    pub(super) fn failed(files: &FileCache, wanted: &Path, e: std::io::Error) -> Error {
        not_found(format!("file not found: {}: {e}", files.shown(wanted)))
    }
}

/// The walk down a relative import's names by handle (spec §13.3,
/// packages.files.walk-by-handle): the importing file's real directory is
/// opened, then each directory on the path in the one before it with
/// `O_DIRECTORY | O_NOFOLLOW`, listed through its handle for the spelling
/// check, and the file in the last one with `O_NOFOLLOW | O_NONBLOCK |
/// O_NOCTTY`. A directory swapped for a link after it was checked is never
/// followed: opening it in its parent's handle fails.
#[cfg(unix)]
mod handle {
    use super::{FileCache, Names, Opened, Together, walked};
    use crate::Result;
    use std::ffi::{CStr, CString, OsStr, OsString};
    use std::fs::{File, Metadata};
    use std::io;
    use std::os::fd::{AsRawFd, FromRawFd, IntoRawFd, OwnedFd};
    use std::os::unix::ffi::{OsStrExt, OsStringExt};
    use std::os::unix::fs::MetadataExt;
    use std::path::{Path, PathBuf};
    use std::rc::Rc;

    /// The file a walk reached: its name in the directory `dir`, and what
    /// `fstatat` saw there. It is opened when it is read, so that the checks
    /// after the walk come first.
    pub(crate) struct Last {
        dir: OwnedFd,
        name: OsString,
        seen: libc::stat,
    }

    impl Last {
        /// Opens and reads it: a regular file, the one seen, of at most
        /// `limit` bytes; `left` are those the build may still read.
        pub(crate) fn read(self, path: &Path, limit: u64, left: u64) -> Opened {
            #[cfg(test)]
            super::tests::OPENED.with(|o| o.borrow_mut().push(path.to_owned()));
            #[cfg(not(test))]
            let _ = path;
            // A link, a directory, a FIFO, a device: never opened.
            if self.seen.st_mode & libc::S_IFMT != libc::S_IFREG {
                return Opened::NotRegular;
            }
            match open_at(&self.dir, &self.name, libc::O_RDONLY | libc::O_NONBLOCK | libc::O_NOCTTY) {
                Ok(fd) => super::regular(File::from(fd), |meta: &Metadata| (meta.dev(), meta.ino()) == id(&self.seen))
                    .map_or_else(|why| why, |file| super::read_opened(file, limit, left)),
                // Replaced by a link (ELOOP) or removed since the check.
                Err(e) if e.raw_os_error() == Some(libc::ELOOP) => Opened::NotRegular,
                Err(e) if e.kind() == io::ErrorKind::NotFound => Opened::Missing,
                Err(e) => Opened::Failed(e.to_string()),
            }
        }
    }

    fn c_name(name: &OsStr) -> io::Result<CString> {
        CString::new(name.as_bytes()).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))
    }

    fn owned(fd: libc::c_int) -> io::Result<OwnedFd> {
        match fd {
            -1 => Err(io::Error::last_os_error()),
            // SAFETY: a descriptor the call just opened, owned by nothing else.
            fd => Ok(unsafe { OwnedFd::from_raw_fd(fd) }),
        }
    }

    /// The directory at `path`, a real path, opened.
    pub(super) fn open_dir(path: &Path) -> io::Result<OwnedFd> {
        let path = c_name(path.as_os_str())?;
        // SAFETY: `path` is a NUL-terminated string that outlives the call.
        owned(unsafe { libc::open(path.as_ptr(), libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC) })
    }

    /// `name` opened in the directory `dir` with `flags`, never through a link at `name`.
    fn open_at(dir: &OwnedFd, name: &OsStr, flags: libc::c_int) -> io::Result<OwnedFd> {
        let name = c_name(name)?;
        let flags = flags | libc::O_NOFOLLOW | libc::O_CLOEXEC;
        // SAFETY: `dir` is an open descriptor and `name` a NUL-terminated string that outlives the call.
        owned(unsafe { libc::openat(dir.as_raw_fd(), name.as_ptr(), flags) })
    }

    /// A test's swap, run between the check and the open of a name.
    #[cfg(test)]
    type Swap = Box<dyn FnMut(&Path)>;

    #[cfg(test)]
    thread_local! {
        /// Called with the path of each name on the walk between its check
        /// and its open: tests swap a directory or the file for a link there.
        pub(crate) static BETWEEN: std::cell::RefCell<Option<Swap>> = const { std::cell::RefCell::new(None) };
    }

    /// The test hook [`BETWEEN`], at `at`.
    fn between(at: &Path) {
        #[cfg(test)]
        BETWEEN.with(|b| {
            if let Some(f) = b.borrow_mut().as_mut() {
                f(at)
            }
        });
        #[cfg(not(test))]
        let _ = at;
    }

    /// What `name` in the directory `dir` is, without following a link.
    fn stat_at(dir: &OwnedFd, name: &OsStr) -> io::Result<libc::stat> {
        let name = c_name(name)?;
        // SAFETY: a `stat` is plain integers, for which all zeros is a valid value.
        let mut st: libc::stat = unsafe { std::mem::zeroed() };
        // SAFETY: `dir` is open, `name` NUL-terminated, and `st` a valid place to write a `stat`.
        match unsafe { libc::fstatat(dir.as_raw_fd(), name.as_ptr(), &mut st, libc::AT_SYMLINK_NOFOLLOW) } {
            0 => Ok(st),
            _ => Err(io::Error::last_os_error()),
        }
    }

    /// The device and inode of a `stat`, as `MetadataExt` gives them.
    #[allow(clippy::unnecessary_cast)] // their types differ between platforms
    fn id(st: &libc::stat) -> (u64, u64) {
        (st.st_dev as u64, st.st_ino as u64)
    }

    /// Sets `errno` to 0, where this binding knows how: whether it did.
    fn clear_errno() -> bool {
        #[cfg(any(target_os = "linux", target_os = "android"))]
        // SAFETY: the calling thread's errno, which it may write.
        unsafe {
            *libc::__errno_location() = 0;
        }
        #[cfg(any(target_vendor = "apple", target_os = "freebsd", target_os = "dragonfly"))]
        // SAFETY: the calling thread's errno, which it may write.
        unsafe {
            *libc::__error() = 0;
        }
        cfg!(any(
            target_os = "linux",
            target_os = "android",
            target_vendor = "apple",
            target_os = "freebsd",
            target_os = "dragonfly"
        ))
    }

    /// The names the directory `dir` lists, read once for a build, through
    /// its handle; None if it can't be listed, or not to the end. An error
    /// when the build has listed too many entries.
    pub(super) fn list(dir: &OwnedFd, files: &mut FileCache) -> Result<Option<Rc<Names>>, Together> {
        let Ok(st) = stat_at(dir, OsStr::new(".")) else { return Ok(None) };
        if let Some(names) = files.listings.get(&id(&st)) {
            return Ok(Some(names.clone()));
        }
        read_names(dir, files.left.entries + 1).map(|names| files.keep_names(id(&st), names)).transpose()
    }

    /// [`list`], read from the directory: at most the first `most` names.
    fn read_names(dir: &OwnedFd, most: usize) -> Option<Names> {
        #[cfg(test)]
        super::tests::LISTED.with(|n| n.set(n.get() + 1));
        // A handle of its own, at the start of the directory, which the stream takes.
        let own = open_at(dir, OsStr::new("."), libc::O_RDONLY | libc::O_DIRECTORY).ok()?.into_raw_fd();
        // SAFETY: `own` is an open directory descriptor; a stream made of it owns it from then on.
        let stream = unsafe { libc::fdopendir(own) };
        if stream.is_null() {
            // SAFETY: no stream took it, so it is still ours to close, once.
            unsafe { libc::close(own) };
            return None;
        }
        let mut names = Names::new();
        let complete = loop {
            if names.len() == most {
                break true;
            }
            let cleared = clear_errno();
            // SAFETY: `stream` is an open directory stream, used by this thread only.
            let entry = unsafe { libc::readdir(stream) };
            if entry.is_null() {
                // The end of the directory, or an error (errno set).
                break !cleared || io::Error::last_os_error().raw_os_error().unwrap_or(0) == 0;
            }
            // SAFETY: the `d_name` of an entry `readdir` returned is a NUL-terminated
            // string, valid until the next call on the stream.
            let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
            // The directory itself and the one above it are no entries.
            if !matches!(name.to_bytes(), b"." | b"..") {
                names.insert(OsString::from_vec(name.to_bytes().to_vec()));
            }
        };
        // SAFETY: the stream is open, and closed once (which closes `own`).
        unsafe { libc::closedir(stream) };
        complete.then_some(names)
    }

    /// The path `names` lead to from the real directory `dir`, walked as
    /// [`super`]'s `walk` describes, by handle; and the file at its end, to
    /// open in its directory's handle.
    pub(crate) fn walk(dir: &Path, names: &[String], files: &mut FileCache) -> Result<(PathBuf, Last)> {
        let wanted = names.iter().fold(dir.to_owned(), |path, name| path.join(name));
        let mut handle = open_dir(dir).map_err(|e| walked::failed(files, &wanted, e))?;
        let mut at = dir.to_owned();
        for (i, name) in names.iter().enumerate() {
            let Some(listed) = list(&handle, files).map_err(Together::error)? else {
                return Err(walked::unlistable(files, &wanted, &at));
            };
            if !listed.contains(OsStr::new(name)) {
                return Err(walked::unspelled(files, &wanted, name));
            }
            at.push(name);
            let name_os = OsStr::new(name);
            let st = stat_at(&handle, name_os).map_err(|e| walked::failed(files, &wanted, e))?;
            let kind = st.st_mode & libc::S_IFMT;
            if kind == libc::S_IFLNK {
                return Err(walked::link(name));
            }
            between(&at);
            if i + 1 < names.len() {
                if kind != libc::S_IFDIR {
                    return Err(walked::not_dir(files, &wanted, name));
                }
                // In its parent's handle, without following a link: one swapped in
                // since is refused (ELOOP on Linux, ENOTDIR on macOS).
                handle = match open_at(&handle, name_os, libc::O_RDONLY | libc::O_DIRECTORY) {
                    Ok(next) => next,
                    Err(e) => {
                        let now = stat_at(&handle, name_os).map(|st| st.st_mode & libc::S_IFMT);
                        return Err(match now {
                            Ok(libc::S_IFLNK) => walked::link(name),
                            Ok(kind) if kind != libc::S_IFDIR => walked::not_dir(files, &wanted, name),
                            // Not readable: it can't be listed, so it lists nothing (§13.3, "Spelling").
                            Ok(_) if e.raw_os_error() == Some(libc::EACCES) => walked::unlistable(files, &wanted, &at),
                            _ => walked::failed(files, &wanted, e),
                        });
                    }
                };
                continue;
            }
            return Ok((at, Last { dir: handle, name: name.into(), seen: st }));
        }
        unreachable!("a relative import names a file")
    }
}

/// Whether `lstat` saw a symbolic link (on Windows, any reparse point: a junction too).
#[cfg(not(unix))]
fn is_link(meta: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        /// `FILE_ATTRIBUTE_REPARSE_POINT`.
        const REPARSE_POINT: u32 = 0x400;
        if meta.file_attributes() & REPARSE_POINT != 0 {
            return true;
        }
    }
    meta.file_type().is_symlink()
}

/// The path `names` lead to from the real directory `dir`, walked down one
/// name at a time (spec §13.3, "Resolution"): each name listed by its
/// directory byte for byte (on file systems that ignore case or Unicode
/// normalization, `./Billing/common` doesn't find
/// `billing/common.schema.haus`; a directory that can't be listed lists
/// nothing), and none a symbolic link, checked without following it, so
/// nothing behind a link is looked at; each name but the last a directory.
/// The path reached has no links: it is a real path.
///
/// This walk is by path, where there is no `openat` (Windows: reparse
/// points are checked at each name, and the file is opened with
/// `FILE_FLAG_OPEN_REPARSE_POINT`): a directory on the path swapped for a
/// link between this walk and the open can still be followed there (spec
/// §13.3, packages.files.walk-by-handle; the file opened is still checked to
/// be a regular file). On Unix, [`handle::walk`] walks by handle.
#[cfg(not(unix))]
fn walk(dir: &Path, names: &[String], files: &mut FileCache) -> Result<PathBuf> {
    let wanted = names.iter().fold(dir.to_owned(), |path, name| path.join(name));
    let mut at = dir.to_owned();
    for (i, name) in names.iter().enumerate() {
        let Some(listed) = files.list(&at).map_err(Together::error)? else {
            return Err(walked::unlistable(files, &wanted, &at));
        };
        if !listed.contains(OsStr::new(name)) {
            return Err(walked::unspelled(files, &wanted, name));
        }
        at.push(name);
        let meta = fs::symlink_metadata(&at).map_err(|e| walked::failed(files, &wanted, e))?;
        if is_link(&meta) {
            return Err(walked::link(name));
        }
        if i + 1 < names.len() && !meta.is_dir() {
            return Err(walked::not_dir(files, &wanted, name));
        }
    }
    Ok(at)
}

/// Fails if the file at `path` (a real path) is in a package's directory
/// (spec §13.3, "Imports"): the directories from its own up to the build's
/// `root`, the root included, each a package's when it lists `package.haus`.
/// One that can't be listed can't show whether it is a package's: the import
/// fails (`import-not-found`), never passes as one outside a package.
fn in_package(path: &Path, root: Option<&Path>, files: &mut FileCache) -> Result<()> {
    for dir in path.ancestors().skip(1).take_while(|d| root.is_none_or(|root| d.starts_with(root))) {
        let Some(names) = files.list(dir).map_err(Together::error)? else {
            return Err(not_found(format!(
                "whether {} is a package's directory can't be checked (it can't be listed); it is not read",
                files.shown(dir)
            )));
        };
        if names.contains(OsStr::new(MANIFEST)) {
            let (path, dir) = (files.shown(path), files.shown(dir));
            let reason = format!("{path} is in the package directory {dir}: import the package by its name");
            return Err(Error::new(ErrorCode::PackagePath, reason));
        }
    }
    Ok(())
}

/// The real path of the root schema file at `path` (the entry file), not
/// read yet: the build's root is checked against it first ([`build_root`]),
/// then [`read_root`] reads it.
pub(crate) fn root_path(path: &Path) -> Result<PathBuf> {
    path.canonicalize().map_err(|e| Error::at(path, ErrorCode::ImportNotFound, e))
}

/// The text of the root schema file `path`, whose real path is `real`
/// ([`root_path`]). A package's `schema.haus` is read as one.
pub(crate) fn read_root(path: &Path, real: &Path, files: &mut FileCache) -> Result<Rc<str>> {
    let named = |e: Error| e.in_file(path);
    let kind = match in_package_dir(real, files).map_err(named)? {
        true => Kind::PackageSchema,
        false => Kind::Schema,
    };
    files.schema(real, kind, || format!("file not found: {}", shown(path))).map_err(named)
}

/// The build's root (spec §13.3, "The root") for the entry file whose real
/// path is `entry`: the real path of `option`, a directory that contains the
/// entry file (`import-outside-root` if it doesn't, `import-not-found` if it
/// isn't there), or by default the directory of `entry`. A relative `option`
/// is relative to the directory of `entry`. Errors have no place.
pub(crate) fn build_root(entry: &Path, option: Option<&Path>) -> Result<PathBuf> {
    let dir = entry.parent().unwrap_or(entry);
    let Some(option) = option else {
        return Ok(dir.to_owned());
    };
    let root = dir.join(option).canonicalize().map_err(|e| {
        Error::new(ErrorCode::ImportNotFound, format!("the root {} given doesn't exist: {e}", shown(option)))
    })?;
    match root.is_dir() && entry.starts_with(&root) {
        true => Ok(root),
        false => {
            let reason = format!(
                "the root {} given doesn't contain the schema file the build starts from, {}",
                shown(option),
                entry.file_name().map_or_else(|| shown(entry), |n| shown(Path::new(n)))
            );
            Err(Error::new(ErrorCode::ImportOutsideRoot, reason).with_hint(ROOT_HINT))
        }
    }
}

/// Whether the file at `path` is a package's `schema.haus`: next to a `package.haus`.
pub(crate) fn is_package_schema(path: &Path) -> bool {
    path.file_name() == Some(SCHEMA.as_ref()) && path.parent().is_some_and(has_manifest)
}

/// [`is_package_schema`], its directory listed once for the build.
fn in_package_dir(path: &Path, files: &mut FileCache) -> Result<bool> {
    match path.parent().filter(|_| path.file_name() == Some(SCHEMA.as_ref())) {
        Some(dir) => files.has_manifest(dir),
        None => Ok(false),
    }
}

/// The package whose `schema.haus` is the file at `path` (a real path), if
/// it is one, with its manifest checked.
pub(crate) fn package_of(path: &Path, files: &mut FileCache) -> Result<Option<Found>> {
    if !in_package_dir(path, files)? {
        return Ok(None);
    }
    let dir = path.parent().unwrap_or(path);
    let (manifest, manifest_text) = files.manifest(dir)?;
    Ok(Some(Found { manifest, dir: dir.to_owned(), manifest_text }))
}

/// The names on the entry file's path from the build's root (its directories
/// and its own name) are path names as an import spells them (grammar.ebnf
/// `path_name`), so that every id has one form (spec §13.3,
/// packages.identity.entry-names): else `import-not-found`, naming the first
/// that isn't, before the file is read.
pub(crate) fn entry_names(root: &Path, entry: &Path) -> Result<()> {
    let names = relative(root, entry);
    match names.components().map(|c| c.as_os_str()).find(|n| !n.to_str().is_some_and(is_path_name)) {
        None => Ok(()),
        Some(name) => Err(not_found(format!(
            "\"{}\" on the entry file's path is not a name an import can spell (a letter, digit, _ or - first, \
             then letters, digits, _ . -): its types would have no id",
            quote(&name.to_string_lossy())
        ))),
    }
}

/// A name of a path as an import spells it (grammar.ebnf `path_name`): `[A-Za-z0-9_-][A-Za-z0-9_.-]*`.
fn is_path_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes.next().is_some_and(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
        && bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
}

/// The id of a file outside packages: its path from `base` (the build's
/// root), `/`-separated, without `.schema.haus` at its end (`billing/common`;
/// an entry file `app.haus` keeps its whole name). Different files have
/// different ids.
pub(crate) fn relative_id(base: &Path, path: &Path) -> String {
    let id = relative(base, path).components().map(|c| c.as_os_str().to_string_lossy()).collect::<Vec<_>>().join("/");
    id.strip_suffix(EXTENSION).map(str::to_owned).unwrap_or(id)
}

/// The id of a file outside packages, as given or built, prefixed with
/// `./` (spec §13.3, "Identity", packages.identity.file-prefix): so it never
/// has the form of a package's id (`@org/name@N`), a standard module's
/// (`std/uuid`) or the prelude's, and a codec selected for their types never
/// applies to a file's. `order` gives `./order`; one given that starts with
/// `./` already is kept.
pub(crate) fn file_id(id: String) -> String {
    match id.starts_with("./") {
        true => id,
        false => format!("./{id}"),
    }
}

fn not_found(reason: String) -> Error {
    Error::new(ErrorCode::ImportNotFound, reason)
}

/// `file-too-large`: the file shown as `path` has `size` bytes.
fn too_large(path: &str, size: u64) -> Error {
    let reason = format!("{path} has {size} bytes, more than 1 MiB; it is not read");
    Error::new(ErrorCode::FileTooLarge, reason)
}

#[cfg(test)]
pub(crate) mod tests {
    use std::cell::{Cell, RefCell};
    use std::path::{Path, PathBuf};

    thread_local! {
        /// Every file opened on this thread, in order.
        pub(crate) static OPENED: RefCell<Vec<PathBuf>> = const { RefCell::new(vec![]) };
        /// How many directories were listed on this thread for a [`super::FileCache`].
        pub(crate) static LISTED: Cell<usize> = const { Cell::new(0) };
    }

    /// A file imported by two files is read once, by its real path (spec
    /// §13.3): `a` imports `x` and `sub/b`, which imports `x` as `../x`.
    #[test]
    fn a_file_is_read_once() {
        use crate::{NoImports, Schema};
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("app");
        fs::create_dir_all(app.join("sub")).unwrap();
        fs::write(app.join("x.schema.haus"), "type X = Int").unwrap();
        fs::write(app.join("sub/b.schema.haus"), "import ../x (X)\ntype B = X").unwrap();
        fs::write(app.join("a.schema.haus"), "import ./x (X)\nimport ./sub/b (B)\ntype A = { x: X, b: B }").unwrap();
        OPENED.with(|o| o.borrow_mut().clear());
        Schema::load(app.join("a.schema.haus"), &NoImports).unwrap();
        let x = app.join("x.schema.haus").canonicalize().unwrap();
        let opened = OPENED.with(|o| o.borrow().clone());
        let x_opens = opened.iter().filter(|p| p.canonicalize().ok().as_ref() == Some(&x)).count();
        assert_eq!(x_opens, 1, "{opened:?}");
    }

    /// What an import names is looked up once for a build, however many
    /// imports name it, and each directory is listed once, for all the files
    /// in it, for spelling and to see that it is no package's: 100 imports
    /// of `./sub/x`, then one of `./sub/y`, list the root and `sub`.
    #[cfg(unix)]
    #[test]
    fn imports_are_looked_up_once() {
        use crate::{NoImports, Schema, Sources};
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        let sub = dir.path().join("sub");
        fs::create_dir(&sub).unwrap();
        let types = |n: usize| (0..n).map(|i| format!("type T{i} = Int\n")).collect::<String>();
        fs::write(sub.join("x.schema.haus"), types(100)).unwrap();
        fs::write(sub.join("y.schema.haus"), "type Y = Int").unwrap();
        let imports: String = (0..100).map(|i| format!("import ./sub/x (T{i})\n")).collect();
        let entry = dir.path().join("a.schema.haus");
        fs::write(&entry, imports + "import ./sub/y (Y)\ntype A = { t: T99, y: Y }").unwrap();
        let counted = |load: &dyn Fn()| {
            OPENED.with(|o| o.borrow_mut().clear());
            LISTED.set(0);
            load();
            (OPENED.with(|o| o.borrow().len()), LISTED.get())
        };
        assert_eq!(counted(&|| drop(Schema::load(&entry, &NoImports).unwrap())), (3, 2));
        assert_eq!(counted(&|| drop(Sources::read(&entry).unwrap())), (3, 2));
    }

    /// The files of a build have at most 16 MiB together, whether they are
    /// read or given: the one over it isn't read.
    #[test]
    fn the_texts_of_a_build_are_limited_together() {
        use crate::{Explicit, NoImports, Package, Schema, Sources, read_folder};
        use std::fs;
        let code = |e: crate::Error| e.code().unwrap().as_str();
        let import = |i: usize| format!("import ./f{i} (T{i})\n");
        // Each file of exactly 1 MiB, the entry file too.
        let padded = |text: String| text.clone() + &" ".repeat((1 << 20) - text.len());
        let file = |i: usize| padded(format!("type T{i} = Int"));
        let entry = |n: usize| (0..n).map(import).chain(["type A = T0".to_owned()]).collect::<String>();
        let dir = tempfile::tempdir().unwrap();
        for i in 0..20 {
            fs::write(dir.path().join(format!("f{i}.schema.haus")), file(i)).unwrap();
        }
        let path = dir.path().join("a.schema.haus");
        for (files, ok) in [(15, true), (16, false), (20, false)] {
            fs::write(&path, padded(entry(files))).unwrap();
            OPENED.with(|o| o.borrow_mut().clear());
            let loaded = Schema::load(&path, &NoImports).map(drop).map_err(code);
            // Up to the first file over the limit, which is opened to see its size.
            assert_eq!(OPENED.with(|o| o.borrow().len()), files.min(16) + 1, "{files}");
            let read = Sources::read(&path).map_err(code);
            let given = (0..files).map(|i| (format!("f{i}.schema.haus"), file(i)));
            let given = given.chain([("a.schema.haus".to_owned(), padded(entry(files)))]);
            let made = Schema::compile(&Sources::make("a.schema.haus", given).unwrap()).map(drop).map_err(code);
            let want = if ok { Ok(()) } else { Err("too-many-files") };
            assert_eq!((loaded, made), (want, want), "{files}");
            assert_eq!(read.and_then(|sources| Schema::compile(&sources).map(drop).map_err(code)), want, "{files}");
        }
        let long = " ".repeat(super::MAX_TEXTS as usize);
        assert_eq!(
            Schema::parse(&(long.clone() + "\n")).unwrap_err().code().map(|c| c.as_str()),
            Some("too-many-files")
        );

        // Packages, as values and in a folder: their manifests count, too.
        let folder = dir.path().join("packages");
        let manifest = |i: usize| format!("{{ name: \"@a/p{i}\", version: \"1.0.0\" }}");
        let imports = |n: usize| (0..n).map(|i| format!("import @a/p{i} (T{i})\n")).collect::<String>() + "type A = T0";
        for i in 0..16 {
            let package = folder.join(format!("p{i}"));
            fs::create_dir_all(&package).unwrap();
            fs::write(package.join("package.haus"), manifest(i)).unwrap();
            fs::write(package.join("schema.haus"), file(i)).unwrap();
            let values = (0..=i).map(|i| Package::make(&manifest(i), &file(i)).unwrap());
            let sources = Sources::make("a.schema.haus", [("a.schema.haus", imports(i + 1))]).unwrap();
            let made = Schema::compile(&sources.with_packages(values).unwrap()).map(drop).map_err(code);
            let given = Explicit::new().folder(&folder).unwrap();
            fs::write(&path, imports(i + 1)).unwrap();
            let loaded = Schema::load(&path, &given).map(drop).map_err(code);
            let want = if i < 15 { Ok(()) } else { Err("too-many-files") };
            assert_eq!((made, loaded), (want, want), "{i}");
            assert_eq!(read_folder(&folder).map(drop).map_err(code), want, "{i}");
        }
    }

    /// A schema of 256 files: one more is refused before it is opened, after
    /// the checks of its path (spec §13.3, packages.relative.check-order); a
    /// file read already is still found, and std/uuid, built in, is none.
    #[test]
    fn one_schema_file_too_many_is_not_opened() {
        use crate::{Explicit, NoImports, Package, Schema, Sources};
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        let write = |name: &str, text: &str| fs::write(dir.path().join(name), text).unwrap();
        for i in 0..255 {
            write(&format!("f{i}.schema.haus"), &format!("type T{i} = Int\ntype U{i} = Int"));
        }
        write("late.schema.haus", "type L = Int");
        write("large.schema.haus", &" ".repeat((1 << 20) + 1));
        for sub in ["dir.schema.haus", "p", "ids", "ids/schema.haus"] {
            fs::create_dir(dir.path().join(sub)).unwrap();
        }
        write("p/package.haus", "{ name: \"@acme/p\", version: \"1.0.0\" }");
        write("p/x.schema.haus", "type X = Int");
        write("ids/package.haus", "{ name: \"@acme/ids\", version: \"1.0.0\" }");
        let ids = Explicit::new().package(dir.path().join("ids")).unwrap();
        let full: String = (0..255).map(|i| format!("import ./f{i} (T{i})\n")).collect();
        let path = dir.path().join("a.schema.haus");
        for (last, want) in [
            ("import ./f0 (U0)", None),
            ("import ./late (L)", Some("too-many-files")),
            ("import ./large (L)", Some("too-many-files")),
            ("import ./dir (L)", Some("too-many-files")),
            ("import ../late (L)", Some("import-outside-root")),
            ("import ./missing (L)", Some("import-not-found")),
            ("import ./p/x (X)", Some("package-path")),
            ("import @acme/ids (Id)", Some("too-many-files")),
        ] {
            let text = format!("import std/uuid (Uuid)\n{full}{last}\ntype A = Uuid");
            fs::write(&path, &text).unwrap();
            let count = || OPENED.with(|o| std::mem::take(&mut *o.borrow_mut())).len();
            let code = |e: crate::Error| e.code().unwrap().as_str();
            count();
            assert_eq!(Schema::load(&path, &ids).map(drop).map_err(code).err(), want, "{last}");
            // The package's manifest, which is no schema file, is read.
            assert_eq!(count(), 256 + usize::from(last.contains('@')), "{last}");
            // Reading apart from compiling: packages are left to the compile.
            let read = Sources::read(&path).map(drop).map_err(code).err();
            assert_eq!(read, want.filter(|_| !last.contains('@')), "{last}");
            assert_eq!(count(), 256, "{last}");
        }
        fs::write(&path, format!("{full}import std/uuid (Uuid)\ntype A = Uuid")).unwrap();
        assert_eq!(Schema::load(&path, &NoImports).unwrap().files().len(), 257);
        // The same for files and packages given as values.
        let files = (0..255).map(|i| (format!("f{i}.schema.haus"), format!("type T{i} = Int")));
        let entry = |last: &str| ("a.schema.haus".to_owned(), format!("{full}{last}\ntype A = Int"));
        let make = |last: &str| Sources::make("a.schema.haus", files.clone().chain([entry(last)])).unwrap();
        assert!(Schema::compile(&make("import std/uuid (Uuid)")).is_ok());
        let package = Package::make("{ name: \"@acme/ids\", version: \"1.0.0\" }", "type Id = Int").unwrap();
        let given = make("import @acme/ids (Id)").with_package(package).unwrap();
        assert_eq!(Schema::compile(&given).unwrap_err().code().unwrap().as_str(), "too-many-files");
    }

    /// Too many entries in the directories that imports are looked up in:
    /// an error, before the names are looked at; the limit itself is no error.
    #[test]
    fn the_entries_of_the_directories_listed_are_limited_together() {
        use super::{FileCache, Left, file};
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        fs::create_dir(root.join("sub")).unwrap();
        fs::write(root.join("sub/x.schema.haus"), "type X = Int").unwrap();
        for i in 0..7 {
            fs::write(root.join(format!("{i}")), "").unwrap();
        }
        // Eight entries in the root, one in `sub`.
        let read = |entries: usize| {
            let mut files = FileCache { left: Left { entries, ..Left::default() }, ..FileCache::new() };
            files.set_root(root.clone());
            let from = root.join("a.schema.haus");
            // Twice: each directory is counted once.
            let first = file("./sub/x", Some(&from), None, &mut files).map(drop);
            first.and_then(|()| file("./y", Some(&from), None, &mut files).map(drop))
        };
        let code = |entries: usize| read(entries).unwrap_err().code().unwrap().as_str();
        assert_eq!((code(7), code(8), code(0)), ("too-many-files", "too-many-files", "too-many-files"));
        assert_eq!(code(9), "import-not-found");
        // The packages of a folder.
        let mut files = FileCache { left: Left { entries: 1, ..Left::default() }, ..FileCache::new() };
        fs::write(root.join("sub/package.haus"), "").unwrap();
        assert_eq!(files.has_manifest(&root.join("sub")).unwrap_err().code().unwrap().as_str(), "too-many-files");
    }

    /// Loads `app/a.schema.haus`, which imports `./sub/x`, with `swap` run
    /// between the check and the open of each name of the walk; `outside/x`
    /// is what a link would lead to.
    #[cfg(unix)]
    fn load_swapped(swap: impl FnMut(&Path) + 'static) -> (PathBuf, crate::Result<crate::Schema>) {
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let app = root.join("app");
        fs::create_dir_all(app.join("sub")).unwrap();
        fs::create_dir_all(root.join("outside")).unwrap();
        fs::write(app.join("sub/x.schema.haus"), "type X = Int").unwrap();
        fs::write(root.join("outside/x.schema.haus"), "type X = String").unwrap();
        fs::write(app.join("a.schema.haus"), "import ./sub/x (X)\ntype A = X").unwrap();
        super::handle::BETWEEN.with(|b| *b.borrow_mut() = Some(Box::new(swap)));
        let loaded = crate::Schema::load(app.join("a.schema.haus"), &crate::NoImports);
        super::handle::BETWEEN.with(|b| *b.borrow_mut() = None);
        // The temporary directory lives until here.
        (app, loaded)
    }

    /// A directory on an import's path swapped for a link after the walk
    /// checked it is not followed (spec §13.3, packages.files.walk-by-handle):
    /// it is opened in its parent's handle without following a link.
    #[cfg(unix)]
    #[test]
    fn a_directory_swapped_for_a_link_is_not_followed() {
        use std::os::unix::fs::symlink;
        let (_, loaded) = load_swapped(|at: &Path| {
            if at.ends_with("app/sub") {
                std::fs::rename(at, at.with_file_name("sub.real")).unwrap();
                symlink("../outside", at).unwrap();
            }
        });
        let e = loaded.expect_err("the link is followed");
        assert_eq!(e.code(), Some(haus::ErrorCode::ImportNotFound), "{e}");
        assert!(e.to_string().contains("symbolic link"), "{e}");
    }

    /// The file itself swapped for a link after the walk checked it is not
    /// followed either: it is opened without following a link at its name.
    #[cfg(unix)]
    #[test]
    fn a_file_swapped_for_a_link_is_not_followed() {
        use std::os::unix::fs::symlink;
        let (_, loaded) = load_swapped(|at: &Path| {
            if at.ends_with("sub/x.schema.haus") {
                std::fs::rename(at, at.with_file_name("x.real")).unwrap();
                symlink("../../outside/x.schema.haus", at).unwrap();
            }
        });
        let e = loaded.expect_err("the link is followed");
        assert_eq!(e.code(), Some(haus::ErrorCode::ImportNotFound), "{e}");
        assert!(e.to_string().contains("not a regular file"), "{e}");
    }

    /// Without a swap, the same walk loads the file.
    #[cfg(unix)]
    #[test]
    fn the_walk_by_handle_reads_the_file() {
        let (_, loaded) = load_swapped(|_: &Path| {});
        assert!(loaded.is_ok(), "{:?}", loaded.err());
    }

    /// Each use of a file read once keeps its own checks: a package's files
    /// are never read through a link, and a manifest has its own limit.
    #[cfg(unix)]
    #[test]
    fn each_use_keeps_its_checks() {
        use super::{FileCache, Kind, Opened};
        use std::fs;
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let (file, link) = (dir.path().join("x.schema.haus"), dir.path().join("schema.haus"));
        fs::write(&file, "type X = Int\n".repeat(8000)).unwrap();
        symlink("x.schema.haus", &link).unwrap();
        let mut files = FileCache::new();
        assert!(matches!(files.open(&file, Kind::Schema), Opened::Read(_)));
        assert!(matches!(files.open(&link, Kind::PackageSchema), Opened::NotRegular));
        assert!(matches!(files.open(&link, Kind::Schema), Opened::NotRegular));
        assert!(matches!(files.open(&file, Kind::Manifest), Opened::TooLarge(104000)));
    }

    /// Names the build looks up itself are spelled exactly (spec §13.3,
    /// "Spelling"), also on file systems that ignore case.
    #[test]
    fn names_are_spelled_exactly() {
        use super::{FileCache, Kind, Opened};
        use std::fs;
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("Package.haus"), "{ name: \"@a/b\", version: \"1.0.0\" }").unwrap();
        let mut files = FileCache::new();
        assert!(matches!(files.open(&dir.path().join("package.haus"), Kind::Manifest), Opened::Missing));
        assert!(!crate::packages::has_manifest(dir.path()));
    }

    /// Messages show paths relative to the build's root (spec §13.3).
    #[test]
    fn paths_relative_to_the_root() {
        use super::relative;
        let root = Path::new("/home/someone/proj/app");
        assert_eq!(relative(root, Path::new("/home/someone/proj/app/x.schema.haus")), Path::new("x.schema.haus"));
        assert_eq!(relative(root, Path::new("/home/someone/proj/vendor/x")), Path::new("../vendor/x"));
        assert_eq!(relative(root, root), Path::new("."));
    }

    /// A file's id starts with `./`, so it never has the form of a package's
    /// id, a standard module's or the prelude's (spec §13.3, "Identity").
    #[test]
    fn file_ids_start_with_dot_slash() {
        use super::{file_id, relative_id};
        assert_eq!(file_id("@acme/x@1".into()), "./@acme/x@1");
        assert_eq!(
            file_id(format!("@acme/{}", relative_id(Path::new("/p"), Path::new("/p/x@1.schema.haus")))),
            "./@acme/x@1"
        );
        assert_eq!(file_id("shop/x".into()), "./shop/x");
        assert_eq!(file_id(relative_id(Path::new("/p"), Path::new("/p/std/uuid.schema.haus"))), "./std/uuid");
        assert_eq!(file_id("prelude".into()), "./prelude");
        assert_eq!(file_id("./order".into()), "./order");
    }
}
