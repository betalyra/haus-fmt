//! The codes of diagnostics: the catalogue's (spec §17), and those that only
//! `haus package check` reports, about the files of package managers next to
//! a schema package. A build reads none of these files, so no library has
//! these codes.

use haus::ErrorCode;

/// The code of a diagnostic.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Code {
    /// A code of the catalogue.
    Catalogue(ErrorCode),
    Package(PackageCode),
}

/// What is wrong with how a schema package is published.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PackageCode {
    /// A package manager's file gives the package another version than its
    /// `package.haus`, or none.
    Version,
    /// The `name` of `package.json` isn't the one of `package.haus`: imports
    /// name a package by its manifest's name.
    Name,
    /// A package manager's configuration doesn't ship `package.haus` or
    /// `schema.haus`.
    Files,
    /// A package manager's file can't be read as one: a `package.json` that
    /// isn't a JSON object or has no `name`, a `Cargo.toml` or
    /// `pyproject.toml` that isn't valid TOML, a `Cargo.toml` without
    /// `[package]`.
    Wrapper,
    /// The package runs code when it is installed: an npm `preinstall`,
    /// `install` or `postinstall` script, or a `binding.gyp`. A schema
    /// package is data (packages.md §5).
    InstallScript,
    /// Generated code can't name the package's crate: its `links` is missing
    /// or isn't its library's name, or a crate depends on a schema package's
    /// crate under another name.
    Crate,
    /// The schema imports a package that a package manager's file doesn't
    /// declare as a dependency, so who installs the package wouldn't get it.
    Undeclared,
}

impl PackageCode {
    fn as_str(self) -> &'static str {
        match self {
            PackageCode::Version => "package-version",
            PackageCode::Name => "package-name",
            PackageCode::Files => "package-files",
            PackageCode::Wrapper => "package-wrapper",
            PackageCode::InstallScript => "package-install-script",
            PackageCode::Crate => "package-crate",
            PackageCode::Undeclared => "undeclared-package",
        }
    }

    /// The usual fix.
    fn hint(self) -> &'static str {
        match self {
            PackageCode::Version => "Release both with the same version: change them together.",
            PackageCode::Name => {
                "Publish the package under its manifest's name: make the `name` of `package.json` the same."
            }
            PackageCode::Files => "List `package.haus` and `schema.haus` in what the package manager ships.",
            PackageCode::Wrapper => "Fix the file so that its package manager can read it.",
            PackageCode::InstallScript => {
                "Remove the script: a schema package is its manifest and its schema (its rules are in the schema), and \
                 needs nothing run."
            }
            PackageCode::Crate => {
                "Set `links` to the library's name in `[package]`, and depend on schema package crates under their own \
                 names."
            }
            PackageCode::Undeclared => "Declare the package as a dependency in the wrapper.",
        }
    }
}

impl Code {
    /// Its name: `package-version`.
    pub fn as_str(self) -> &'static str {
        match self {
            Code::Catalogue(code) => code.as_str(),
            Code::Package(code) => code.as_str(),
        }
    }

    /// The usual fix.
    pub fn hint(self) -> &'static str {
        match self {
            Code::Catalogue(code) => code.hint(),
            Code::Package(code) => code.hint(),
        }
    }

    /// Where it is documented.
    pub fn docs(self) -> String {
        match self {
            Code::Catalogue(code) => code.docs(),
            Code::Package(code) => format!("https://haus-fmt.org/docs/cli#{}", code.as_str()),
        }
    }
}

impl From<ErrorCode> for Code {
    fn from(code: ErrorCode) -> Code {
        Code::Catalogue(code)
    }
}

impl From<PackageCode> for Code {
    fn from(code: PackageCode) -> Code {
        Code::Package(code)
    }
}
