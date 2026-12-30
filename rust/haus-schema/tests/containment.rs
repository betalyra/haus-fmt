//! Unix only: links, FIFOs and permissions as Unix has them.
#![cfg(unix)]

//! A schema package is a directory with `package.haus` and `schema.haus`
//! (spec §13.3). Both are regular files, never symbolic links (the package
//! directory may be one); its schema imports other packages by name, never files;
//! application files don't import files inside a package directory. Errors
//! have the code `package-path` and never quote a file that wasn't read. And
//! imports name only major versions.
#![cfg(unix)]

use haus::ErrorCode;
use haus_schema::{Error, Explicit, Options, Packages, Schema};
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use tempfile::TempDir;

const SECRET: &str = "API_TOKEN=hunter2";
const MONEY: &str = "type Money = closed < Money Decimal Currency >\ntype Currency = < >";
const MANIFEST: &str = "{ name: \"@acme/evil\", version: \"1.2.0\" }";
const PKG: &str = "vendor/evil";

fn write(path: &Path, text: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
}

/// An app, `app/main.schema.haus` with `main`, with `files` around it, and a
/// directory `secret` with files that must never be read.
struct App {
    dir: TempDir,
}

impl App {
    fn new(files: &[(&str, &str)], main: &str) -> App {
        let app = App { dir: tempfile::tempdir().unwrap() };
        write(&app.path("secret/creds.txt"), SECRET);
        write(&app.path("secret/creds.schema.haus"), SECRET);
        fs::create_dir_all(app.path(PKG)).unwrap();
        for (path, text) in files {
            write(&app.path(path), text);
        }
        write(&app.path("app/main.schema.haus"), main);
        app
    }

    /// An app importing `@acme/evil`, whose package directory has `files`.
    fn importing(files: &[(&str, &str)]) -> App {
        let files: Vec<(String, &str)> = files.iter().map(|(p, t)| (format!("{PKG}/{p}"), *t)).collect();
        let files: Vec<(&str, &str)> = files.iter().map(|(p, t)| (p.as_str(), *t)).collect();
        App::new(&files, "import @acme/evil (Money)\ntype Root = { m: Money }")
    }

    fn path(&self, path: &str) -> PathBuf {
        self.dir.path().join(path)
    }

    /// Loads `app/main.schema.haus` with the package in `vendor/evil` given
    /// (if it has a manifest) and the temporary directory as the build's root.
    fn load(&self) -> Result<Schema, Error> {
        let packages = match self.path(PKG).join("package.haus").symlink_metadata() {
            Ok(_) => Explicit::new().package(self.path(PKG))?,
            Err(_) => Explicit::new(),
        };
        let options = Options { packages: &packages, root: Some(self.dir.path()), ..Options::default() };
        Schema::load_with(self.path("app/main.schema.haus"), &options)
    }

    /// The error, which must be `code` and must not quote the secret.
    fn rejected(&self, code: ErrorCode) -> String {
        let e = self.load().expect_err("rejected");
        let message = e.to_string();
        assert_eq!(e.code().unwrap(), code, "{message}");
        assert!(!message.contains("API_TOKEN") && !message.contains("hunter2"), "{message}");
        message
    }
}

#[test]
fn a_package_is_its_manifest_and_schema_haus() {
    let app = App::importing(&[("package.haus", MANIFEST), ("schema.haus", MONEY)]);
    let schema = app.load().unwrap();
    let ids: Vec<&str> = schema.imported().iter().map(|d| &*d.id).collect();
    assert_eq!(ids, ["@acme/evil@1#Money"]);
}

#[test]
fn other_manifest_fields_are_ignored() {
    let manifest = "{ name: \"@acme/evil\", version: \"1.2.0\", schema: \"../../../../secret/creds.txt\", x: 1 }";
    App::importing(&[("package.haus", manifest), ("schema.haus", MONEY)]).load().unwrap();
}

#[test]
fn a_package_without_schema_haus() {
    let app = App::importing(&[("package.haus", MANIFEST)]);
    assert!(app.rejected(ErrorCode::ImportNotFound).contains("has no schema.haus"));
}

#[test]
fn a_schema_or_manifest_that_links_outside_the_package() {
    let app = App::importing(&[("package.haus", MANIFEST)]);
    symlink(app.path("secret/creds.schema.haus"), app.path(PKG).join("schema.haus")).unwrap();
    assert!(app.rejected(ErrorCode::PackagePath).contains("schema.haus is a symbolic link or not a regular file"));
    let manifest = App::importing(&[("schema.haus", MONEY)]);
    symlink(manifest.path("secret/creds.txt"), manifest.path(PKG).join("package.haus")).unwrap();
    assert!(manifest.rejected(ErrorCode::PackagePath).contains("is a symbolic link"));
}

#[test]
fn a_link_to_the_package_is_followed_a_link_inside_it_is_not() {
    let app = App::new(&[("store/evil/package.haus", MANIFEST), ("store/evil/schema.haus", MONEY)], "");
    fs::remove_dir(app.path(PKG)).unwrap();
    symlink(app.path("store/evil"), app.path(PKG)).unwrap();
    write(&app.path("app/main.schema.haus"), "import @acme/evil (Money)\ntype Root = { m: Money }");
    let schema = app.load().unwrap();
    assert_eq!(&*schema.imported()[0].id, "@acme/evil@1#Money");
    // schema.haus is a regular file, also when its link stays inside the package.
    fs::rename(app.path("store/evil/schema.haus"), app.path("store/evil/real.haus")).unwrap();
    symlink("real.haus", app.path("store/evil/schema.haus")).unwrap();
    app.rejected(ErrorCode::PackagePath);
}

#[test]
fn a_package_schema_imports_no_files() {
    for import in ["./money", "../../../../secret/creds"] {
        let schema = format!("import {import} (Money)\ntype M = Money");
        let app = App::importing(&[("package.haus", MANIFEST), ("schema.haus", &schema), ("money.schema.haus", MONEY)]);
        let message = app.rejected(ErrorCode::PackagePath);
        assert!(message.contains("the schema of @acme/evil can't import files, only packages by name"), "{message}");
    }
}

#[test]
fn app_files_import_no_files_inside_a_package() {
    let files = [
        ("app/vendor/evil/package.haus", MANIFEST),
        ("app/vendor/evil/schema.haus", MONEY),
        ("app/vendor/evil/sub/extra.schema.haus", MONEY),
    ];
    let direct = App::new(&files, "import ./vendor/evil/sub/extra (Money)\ntype Root = Money");
    let message = direct.rejected(ErrorCode::PackagePath);
    assert!(message.contains("is in the package directory") && message.contains("import the package by its name"));
    let linked = App::new(&files, "import ./link/extra (Money)\ntype Root = Money");
    symlink(linked.path("app/vendor/evil/sub"), linked.path("app/link")).unwrap();
    // No link is followed: the walk stops at it, before the package's directory is looked for.
    let message = linked.rejected(ErrorCode::ImportNotFound);
    assert!(message.contains("link is a symbolic link") && !message.contains("evil"), "{message}");
}

#[test]
fn app_files_import_schema_files_anywhere_else() {
    let main = "import ../shared/money (Money)\ntype Root = { m: Money }";
    App::new(&[("shared/money.schema.haus", MONEY)], main).load().unwrap();
    // The extension is always added: `./x.schema.haus` is x.schema.haus.schema.haus.
    let main = "import ../shared/money.schema.haus (Money)\ntype R = Money";
    let twice = App::new(&[("shared/money.schema.haus", MONEY)], main);
    assert!(twice.rejected(ErrorCode::ImportNotFound).contains("money.schema.haus.schema.haus"));
}

#[test]
fn build_scripts_check_the_package_too() {
    let app = App::importing(&[("package.haus", MANIFEST)]);
    symlink(app.path("secret/creds.schema.haus"), app.path(PKG).join("schema.haus")).unwrap();
    let e = Packages::none().with(&app.path(PKG), "acme_evil").err().expect("rejected");
    assert_eq!(e.code().unwrap(), ErrorCode::PackagePath);
    assert!(!e.to_string().contains("API_TOKEN"), "{e}");
}

#[test]
fn imports_name_only_major_versions() {
    for v in ["1.1", "1.1.0", "01", "x", ""] {
        let e = Schema::parse(&format!("import @haus-fmt/money@{v} (Money)\ntype A = Money")).expect_err(v);
        assert_eq!(e.code().unwrap(), ErrorCode::ImportVersion, "@{v}: {e}");
    }
    let e = Schema::parse("import @haus-fmt/money@1.1 (Money)\ntype A = Money").unwrap_err();
    assert_eq!(e.to_string(), "1:1: @haus-fmt/money@1.1: an import names only the major version (@haus-fmt/money@1)");
    assert!(e.hint().contains("dependency range"), "{}", e.hint());
    // `@0` and `@10` are major versions: the import is checked against the package (none here).
    for v in ["0", "10"] {
        let e = Schema::parse(&format!("import @haus-fmt/money@{v} (Money)\ntype A = Money")).unwrap_err();
        assert_eq!(e.code().unwrap(), ErrorCode::ImportUnavailable, "@{v}: {e}");
    }
}

#[test]
fn a_file_path_has_no_tilde() {
    // Grammar `path`: `./a~b` ends before the `~`, where `(` is expected.
    for module in ["./a~b", "../x~y"] {
        let e = Schema::parse(&format!("import {module} (A)\ntype T = A")).expect_err(module);
        assert_eq!(e.code().unwrap(), ErrorCode::SchemaSyntax, "{module}: {e}");
        assert!(e.to_string().starts_with(&format!("1:{}:", module.find('~').unwrap() + 8)), "{module}: {e}");
    }
    // A package's version is read to its end: `1~x` is not a major version.
    let e = Schema::parse("import @a/b@1~x (A)\ntype T = A").unwrap_err();
    assert_eq!(e.code().unwrap(), ErrorCode::ImportVersion, "{e}");
}

#[test]
fn schema_files_have_a_size_limit() {
    let big = format!("type Money = Int\n//{}", "x".repeat(1024 * 1024));
    let app = App::importing(&[("package.haus", MANIFEST), ("schema.haus", &big)]);
    assert!(app.rejected(ErrorCode::FileTooLarge).contains("more than 1 MiB"));
    let app = App::new(&[("app/big.schema.haus", &big)], "import ./big (Money)\ntype Root = Money");
    app.rejected(ErrorCode::FileTooLarge);
    // The root too.
    write(&app.path("app/main.schema.haus"), &big);
    app.rejected(ErrorCode::FileTooLarge);
}

/// Nothing is searched for packages (packages.md §2): one in `node_modules`
/// is not found, whatever declares it.
#[test]
fn node_modules_is_never_read() {
    let files = [
        ("app/package.json", r#"{ "name": "app", "dependencies": { "@acme/evil": "*" } }"#),
        ("app/node_modules/@acme/evil/package.haus", MANIFEST),
        ("app/node_modules/@acme/evil/schema.haus", MONEY),
    ];
    let app = App::new(&files, "import @acme/evil (Money)\ntype Root = { m: Money }");
    assert!(app.rejected(ErrorCode::ImportNotFound).contains("not among the packages given"));
}

/// A file with the entry file's id is the entry file itself, `import-cycle`:
/// it is found, but not read (spec §13.3, "Identity"). From files and from data.
#[test]
fn a_file_with_the_id_of_the_entry_file_is_a_cycle() {
    use haus_schema::Sources;
    let big = " ".repeat(1024 * 1024 + 1);
    let files = [
        ("large", "import ./large (L)\ntype A = L"),
        ("large.schema.haus", big.as_str()),
        ("broken", "import ./a (L)\ntype A = L"),
        ("a.schema.haus", "import ./broken (B)\ntype L = B"),
        ("broken.schema.haus", "type"),
        ("dir", "import ./dir (L)\ntype A = L"),
        ("dir.schema.haus/x", ""),
        ("x.haus", "import ./x (X)\ntype A = X"),
        ("x.schema.haus", "type X = Int"),
        ("link", "import ./link (L)\ntype A = L"),
        // No name ends in a dot, the entry file's neither.
        ("dot.", "type A = Int"),
    ];
    let app = App::new(&files, "type Root = Int");
    symlink("x.schema.haus", app.path("link.schema.haus")).unwrap();
    for (entry, code) in [
        ("large", Some(ErrorCode::ImportCycle)),
        ("broken", Some(ErrorCode::ImportCycle)),
        ("dir", Some(ErrorCode::ImportNotFound)),
        ("link", Some(ErrorCode::ImportNotFound)),
        ("x.haus", None),
        ("dot.", Some(ErrorCode::ImportNotFound)),
    ] {
        let loaded = Schema::load(app.path(entry), &Explicit::new());
        assert_eq!(loaded.err().and_then(|e| e.code()), code, "{entry}");
        let read = Sources::read(app.path(entry));
        assert_eq!(read.err().and_then(|e| e.code()), code, "{entry}, its sources");
    }
    let made = Sources::make("broken", files.into_iter().filter(|(name, _)| !name.starts_with("large"))).unwrap();
    assert_eq!(Schema::compile(&made).unwrap_err().code(), Some(ErrorCode::ImportCycle));
}

/// Relative imports stay inside the build's root (spec §13.3, "The root"):
/// by default the directory of the file loaded, or the root option.
#[test]
fn relative_imports_stay_inside_the_root() {
    let app = App::new(&[("shared/money.schema.haus", MONEY)], "import ../shared/money (Money)\ntype R = Money");
    // The root option is the temporary directory: ../shared is inside it.
    app.load().unwrap();
    // By default the root is app: ../shared goes above it, and nothing is looked at.
    let e = Schema::load(app.path("app/main.schema.haus"), &Explicit::new()).unwrap_err();
    assert_eq!(e.code().unwrap(), ErrorCode::ImportOutsideRoot, "{e}");
    // The import as written, then the path it resolves to from the root (spec §13.3, packages.root.import-in-messages).
    assert!(e.to_string().contains("../shared/money: ../shared/money.schema.haus is above the build's root"), "{e}");
    // A link out of the root is not followed, nor looked behind: not found,
    // without saying where it points.
    fs::create_dir_all(app.path("app/sub")).unwrap();
    symlink(app.path("secret/creds.schema.haus"), app.path("app/sub/creds.schema.haus")).unwrap();
    write(&app.path("app/main.schema.haus"), "import ./sub/creds (X)\ntype R = X");
    let e = Schema::load(app.path("app/main.schema.haus"), &Explicit::new()).unwrap_err();
    assert_eq!(e.code().unwrap(), ErrorCode::ImportNotFound, "{e}");
    assert!(e.to_string().contains("creds.schema.haus is a symbolic link"), "{e}");
    assert!(!e.to_string().contains("API_TOKEN") && !e.to_string().contains("secret"), "{e}");
    // Messages show paths relative to the root, never the directories above it.
    // Both spellings of the temporary directory: on macOS /var/… is a link to /private/var/….
    let tmp = app.dir.path().canonicalize().unwrap();
    let given = app.dir.path().to_path_buf();
    let hidden = |e: &haus_schema::Error| [&tmp, &given].iter().all(|d| !e.to_string().contains(d.to_str().unwrap()));
    assert!(hidden(&e), "{e}");
    write(&app.path("app/main.schema.haus"), "import ./sub/other (X)\ntype R = X");
    let e = Schema::load(app.path("app/main.schema.haus"), &Explicit::new()).unwrap_err();
    assert!(e.to_string().contains("sub/other.schema.haus") && hidden(&e), "{e}");
    // A relative root option is relative to the entry file's real directory (here app/), not the working directory.
    write(&app.path("app/main.schema.haus"), "import ../shared/money (Money)\ntype R = Money");
    let options = Options { root: Some(Path::new("..")), ..Options::default() };
    Schema::load_with(app.path("app/main.schema.haus"), &options).unwrap();
    // A root option that doesn't contain the file: no place.
    let elsewhere = app.path("secret");
    let options = Options { root: Some(&elsewhere), ..Options::default() };
    let e = Schema::load_with(app.path("app/main.schema.haus"), &options).unwrap_err();
    assert_eq!((e.code(), e.path(), e.position()), (Some(ErrorCode::ImportOutsideRoot), None, None), "{e}");
    // The root is checked before the entry file is read: a file too large to read is not opened.
    write(&app.path("app/main.schema.haus"), &format!("type R = Int\n//{}", "x".repeat(1024 * 1024)));
    let e = Schema::load_with(app.path("app/main.schema.haus"), &options).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::ImportOutsideRoot), "{e}");
    let e = haus_schema::Sources::read_with_root(app.path("app/main.schema.haus"), Some(&elsewhere)).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::ImportOutsideRoot), "{e}");
}

/// A directory that can't be listed can't show how a name in it is spelled:
/// the name is not found there (spec §13.3, "Spelling"). Permissions don't
/// stop root (uid 0).
#[test]
fn an_unlistable_directory_lists_nothing() {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    let app = App::new(&[("app/sub/x.schema.haus", MONEY)], "import ./sub/x (Money)\ntype R = Money");
    if fs::metadata(app.path("app")).unwrap().uid() == 0 {
        return;
    }
    app.load().unwrap();
    // Searchable (x), not readable (r): the file can be opened, not listed.
    fs::set_permissions(app.path("app/sub"), fs::Permissions::from_mode(0o311)).unwrap();
    let result = app.load();
    fs::set_permissions(app.path("app/sub"), fs::Permissions::from_mode(0o755)).unwrap();
    let e = result.unwrap_err();
    assert_eq!(e.code().unwrap(), ErrorCode::ImportNotFound, "{e}");
    assert!(e.to_string().contains("can't be listed"), "{e}");
}

#[test]
fn a_fifo_is_not_read_and_does_not_block() {
    let app = App::importing(&[("package.haus", MANIFEST)]);
    let fifo = |path: PathBuf| assert!(std::process::Command::new("mkfifo").arg(path).status().unwrap().success());
    fifo(app.path(PKG).join("schema.haus"));
    app.rejected(ErrorCode::PackagePath);
    let app = App::new(&[], "import ./pipe (T)\ntype Root = T");
    fifo(app.path("app/pipe.schema.haus"));
    assert!(app.rejected(ErrorCode::ImportNotFound).contains("not a regular file"));
}

#[test]
fn a_schema_reaches_at_most_256_files() {
    for (n, ok) in [(255, true), (256, false)] {
        let files: Vec<(String, String)> =
            (0..n).map(|i| (format!("app/f{i}.schema.haus"), format!("type T{i} = Int"))).collect();
        let files: Vec<(&str, &str)> = files.iter().map(|(p, t)| (p.as_str(), t.as_str())).collect();
        let imports: String = (0..n).map(|i| format!("import ./f{i} (T{i})\n")).collect();
        let app = App::new(&files, &format!("{imports}type Root = Int"));
        match ok {
            true => assert_eq!(app.load().unwrap().files().len(), 256),
            false => assert!(app.rejected(ErrorCode::TooManyFiles).contains("more than 256")),
        }
    }
}

#[test]
fn messages_escape_and_cut_text_from_files() {
    let name = format!("@acme/\u{202e}{}", "x".repeat(100));
    let app = App::importing(&[
        ("package.haus", &format!("{{ name: {name:?}, version: \"1.0.0\" }}")),
        ("schema.haus", MONEY),
    ]);
    let message = app.rejected(ErrorCode::PackageManifest);
    assert!(message.contains("\"@acme/\\u{202E}xxxx") && message.contains("x…\""), "{message}");
    assert!(!message.contains('\u{202e}') && !message.contains(&"x".repeat(40)), "{message}");
}

/// A schema of exactly 256 files, one of them imported again after the last,
/// is within the limit however it is read.
#[test]
fn importing_a_file_again_doesnt_count() {
    let files: Vec<(String, String)> =
        (0..255).map(|i| (format!("app/f{i}.schema.haus"), format!("type T{i} = Int\ntype U{i} = Int"))).collect();
    let files: Vec<(&str, &str)> = files.iter().map(|(p, t)| (p.as_str(), t.as_str())).collect();
    let imports: String = (0..255).map(|i| format!("import ./f{i} (T{i})\n")).collect();
    let app = App::new(&files, &format!("{imports}import ./f0 (U0)\ntype Root = U0"));
    assert_eq!(app.load().unwrap().files().len(), 256);
    assert_eq!(haus_schema::Sources::read(app.path("app/main.schema.haus")).unwrap().files().len(), 256);
}

/// Messages about a package given by its directory, or in a folder, before a
/// build has a root show it relative to the directory above it, never by an
/// absolute path (spec §13.3, packages.root.relative-messages).
#[test]
fn messages_about_packages_given_show_no_absolute_path() {
    let manifest = |version: &str| format!("{{ name: \"@acme/evil\", version: \"{version}\" }}");
    let (good, other) = (manifest("1.2.0"), manifest("1.3.0"));
    let large = format!("{MONEY}\n// {}", "x".repeat(1024 * 1024));
    let app = App::new(
        &[
            ("p/no-manifest/schema.haus", MONEY),
            ("p/bad-manifest/package.haus", "{ name: 1 }"),
            ("p/link/x", ""),
            ("p/no-schema/package.haus", &good),
            ("p/large/package.haus", &good),
            ("p/large/schema.haus", &large),
            ("p/good/package.haus", &good),
            ("p/good/schema.haus", MONEY),
            ("p/other/package.haus", &other),
            ("p/other/schema.haus", MONEY),
            ("p/syntax/package.haus", &good),
            ("p/syntax/schema.haus", "type = 1"),
        ],
        "type Root = Int",
    );
    symlink(app.path("secret/creds.txt"), app.path("p/link/package.haus")).unwrap();
    let (temp, real) = (app.dir.path().to_owned(), app.dir.path().canonicalize().unwrap());
    let shown = |name: &str, error: Option<Error>| {
        let message = error.unwrap_or_else(|| panic!("{name} is accepted")).to_string();
        assert!(!message.contains(temp.to_str().unwrap()) && !message.contains(real.to_str().unwrap()), "{message}");
        assert!(message.contains(name), "{name} in {message}");
    };
    let read = |name: &str| haus_schema::Package::read(app.path("p").join(name));
    for name in ["missing", "no-manifest", "bad-manifest", "link", "no-schema", "large"] {
        shown(name, read(name).err());
    }
    for name in ["missing", "no-manifest", "bad-manifest", "link"] {
        shown(name, Explicit::new().package(app.path("p").join(name)).err());
    }
    for name in ["missing", "no-schema", "bad-manifest", "syntax"] {
        shown(name, Packages::none().with(&app.path("p").join(name), "krate").err());
    }
    shown("other", Explicit::new().package(app.path("p/good")).unwrap().package(app.path("p/other")).err());
    shown("nowhere", Explicit::new().folder(app.path("nowhere")).err());
    // A package given as a value has no directory: its name is shown whole.
    let value = haus_schema::Package::make(&other, MONEY).unwrap();
    shown("<@acme/evil>", Explicit::new().package(app.path("p/good")).unwrap().value(value).err());
}
