//! Which files a command works on, and reading them.

use haus_schema::{MAX_FILE, Opened};
use std::collections::HashSet;
use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// The name standard input is shown with.
pub const STDIN: &str = "<stdin>";

/// One input of a command.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum Target {
    Stdin,
    /// A file the user names: read whatever it is, as standard input is.
    File(PathBuf),
    /// A file found in a directory: read only if it is a regular file.
    Found(PathBuf),
    /// A path that couldn't be found or walked, and why.
    Failed(String, String),
}

impl Target {
    /// Its name: the path as given or found, or `<stdin>` (text shows it [`crate::output::escaped`]).
    pub fn name(&self) -> String {
        match self {
            Target::Stdin => STDIN.to_owned(),
            Target::File(path) | Target::Found(path) => crate::output::name(path),
            Target::Failed(name, _) => name.clone(),
        }
    }

    /// The same input, as if the user named it: a file both named and found is one input.
    fn named(&self) -> Target {
        match self {
            Target::Found(path) => Target::File(path.clone()),
            target => target.clone(),
        }
    }

    /// Whether it is a schema file (`.schema.haus`); standard input is data.
    pub fn is_schema(&self) -> bool {
        match self {
            Target::File(path) | Target::Found(path) => is_schema(path),
            _ => false,
        }
    }

    /// Its bytes. A file the user names may be a FIFO (`haus check <(cmd)`),
    /// which waits for its writer, as `cat` does.
    pub fn read(&self) -> io::Result<Vec<u8>> {
        match self {
            Target::File(path) => std::fs::read(path),
            _ => self.read_regular(),
        }
    }

    /// Its bytes, of a file only if it is a regular one, checked as it is
    /// opened, so that a FIFO or a device doesn't block: for a file found,
    /// not named, or one written back. A link the user names is followed.
    pub fn read_regular(&self) -> io::Result<Vec<u8>> {
        match self {
            Target::Stdin => {
                let mut bytes = Vec::new();
                io::stdin().lock().read_to_end(&mut bytes)?;
                Ok(bytes)
            }
            Target::File(path) => read_opened(haus_schema::open_regular(&path.canonicalize()?)?),
            Target::Found(path) => read_opened(haus_schema::open_regular(path)?),
            Target::Failed(_, why) => Err(io::Error::other(why.clone())),
        }
    }
}

fn read_opened(mut file: File) -> io::Result<Vec<u8>> {
    let size = file.metadata().map_or(0, |m| usize::try_from(m.len()).unwrap_or(0));
    let mut bytes = Vec::with_capacity(size);
    file.read_to_end(&mut bytes)?;
    Ok(bytes)
}

/// The text of a small file beside those checked, for an excerpt or its
/// settings: a schema, a wrapper of a package manager. A regular file, never
/// read through a link, up to the limit of a schema file (1 MiB): None if it
/// is larger.
pub fn read_small(path: &Path) -> io::Result<Option<String>> {
    match haus_schema::read_regular(path, MAX_FILE) {
        Opened::Read(bytes) => Ok(Some(String::from_utf8_lossy(&bytes).into_owned())),
        Opened::TooLarge(_) | Opened::TooMany(_) => Ok(None),
        Opened::Missing => Err(io::ErrorKind::NotFound.into()),
        Opened::NotRegular => Err(io::Error::other("not a regular file")),
        Opened::Failed(e) => Err(io::Error::other(e)),
    }
}

/// [`read_small`], following a link: for a file the user names, or one no
/// line of which is shown.
pub fn read_linked(path: &Path) -> io::Result<Option<String>> {
    read_small(&path.canonicalize()?)
}

pub fn is_schema(path: &Path) -> bool {
    path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.ends_with(".schema.haus") || n == "schema.haus")
}

pub fn is_haus(path: &Path) -> bool {
    path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.ends_with(".haus"))
}

/// The inputs `paths` name, in order: `-` is standard input, a file is
/// itself (whatever its name), and a directory is every file in it that
/// `wanted` accepts, sorted by path, skipping what .gitignore, .ignore and
/// hidden names exclude. Each input is listed once.
pub fn collect(paths: &[PathBuf], wanted: fn(&Path) -> bool) -> Vec<Target> {
    let mut seen = HashSet::new();
    paths.iter().flat_map(|path| expand(path, wanted)).filter(|t| seen.insert(t.named())).collect()
}

fn expand(path: &Path, wanted: fn(&Path) -> bool) -> Vec<Target> {
    if path == Path::new("-") {
        return vec![Target::Stdin];
    }
    match std::fs::metadata(path) {
        Err(e) => vec![Target::Failed(crate::output::name(path), e.to_string())],
        Ok(meta) if meta.is_dir() => walk(path, wanted),
        Ok(_) => vec![Target::File(path.to_owned())],
    }
}

fn walk(dir: &Path, wanted: fn(&Path) -> bool) -> Vec<Target> {
    ignore::WalkBuilder::new(dir)
        .require_git(false)
        .sort_by_file_path(|a, b| a.cmp(b))
        .build()
        .filter_map(|entry| match entry {
            Ok(e) if e.file_type().is_some_and(|t| t.is_file()) && wanted(e.path()) => {
                Some(Target::Found(e.into_path()))
            }
            Ok(_) => None,
            Err(e) => Some(Target::Failed(crate::output::name(dir), e.to_string())),
        })
        .collect()
}
