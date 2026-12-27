# haus packages — draft 0.3

This document is the package layer of haus: where a build gets the schema
packages its imports name (the official packages built into every binding,
packages given as values, packages read from directories), the manifest
fields beyond `name` and `version`, who checks a package's rules, and how
codecs are wired to types. It is a companion to the specification,
[`README.md`](README.md), which it calls "the core": the data syntax, the
layouts, the canonical form and the hash, the error codes, the prelude,
`std/time`, `std/uuid`, the schema language with relative imports, the import syntax and
type ids are the core's (core §10). The rule language, in which a package
writes its rules, is the core's chapter [`rules.md`](rules.md). References
such as "core §13.3" are to sections of the core; the other references are to
this document.

"MUST", "SHOULD" and "MAY" are used as in RFC 2119.

## 1. Versions

This document has its own version. Versions 0.x are drafts, in which anything
may still change, also after the core's 1.0. An implementation states both
versions: "haus 1.0, packages 0.3" (core §10), the package layer's in its
documentation at least; a function of its API that gives the core's version
need not give this one. The places of the errors this
document defines (`package-version`, `duplicate-package`, a manifest's errors) are informative, as the places of errors in schema
files are (core §8). The error codes are the core's catalogue (core §17).

Draft 0.2 changed draft 0.1 in these points: packages can be given as values
(§3); the official packages are built into every binding and can't be
replaced (§3); no implementation looks for installed packages any more (the
npm lookup of 0.1 is gone, §2).

Draft 0.3 changes draft 0.2 in these points:

- A package's rules are written in its `schema.haus`, in the rule language
  ([`rules.md`](rules.md)), and every schema binding checks them, always
  (§6). A rule is no longer prose with test vectors and code in each binding.
- So these are gone: the manifest's `rules` field (a manifest that still has
  one is `package-manifest`, §4), the `rules/` documents and their vectors,
  the error codes `missing-rule` and `rule-vectors`, packages taken
  shape-only, rules supplied by the program, and the `rule` member of
  `rule-rejected`. Profiles are no longer defined: a check with several
  definitions is a type for each (core §13.1). The rule `iso` of
  `@haus-fmt/money` is now the rule of its type `Currency`.
- `@haus-fmt/uuid` is no longer an official package: its type is `Uuid` of
  the standard module `std/uuid` (core §13.2).
- Codecs carry no rules: a codec chooses a host type, and runs after the
  schema's check, rules included (§7).
- Two different packages with one name are `duplicate-package` when the
  compile starts, whether a schema imports them or not (§3).
- A call that reads and compiles reads a package's files when the compile
  needs them, not before (§2).

What a schema package is, its manifest's `name` and `version`, the identity of
its types, what imports may do and the version policy are in core §13.3. This
document says where an import's package comes from, and what a build checks
on the way.

## 2. Where packages come from

Resolution follows five principles, and the requirements below apply them; an implementation for another language derives its own from them the same way:

<!-- rule: packages.principles.own-files -->
1. A build reads only a package's own files, and those are plain files, never links.
   <!-- rule: packages.principles.declared-places -->
2. Packages are found only where the build declared them, never because something happens to be nearby or in a shared place.
   <!-- rule: packages.principles.no-silent-sharing -->
3. Two different packages never share a name silently.
   <!-- rule: packages.principles.bounded-work -->
4. The work is bounded: sizes, the number of files, their bytes together, each file read once and each directory listed once.
   <!-- rule: packages.principles.escaped-text -->
5. Text from files is never repeated unescaped.

<!-- rule: packages.lookup.given-only -->
Where an implementation gets packages is part of the security model (core §9.2). A build has the packages it is given, and looks for none. It MUST take them only from:

- the official packages built into the implementation (§3);
- packages the program gives it as values (§3), such as the bundle of a library that the program imported with its language's own imports;
- packages read from directories given to it explicitly (below).

<!-- rule: packages.lookup.no-search -->
No implementation searches for packages, neither a library nor a tool: none looks in a project's `node_modules`, a Python environment's `site-packages`, a package manager's cache or install location, or a directory above the schema, also when one is next to its files. A package that a package manager installs reaches a build as the library that carries it, which the program imports and passes as a value (§3), or as a directory the program gives. Cargo's build-script metadata (§3, "Cargo") is how Rust passes a crate's package to the crates that depend on it, not a search.

<!-- rule: packages.lookup.never-global -->
So packages never come from global or environment-wide locations (npm's global folder, `NODE_PATH`, a shared cache), and never from the network.

**Packages read from directories.** A program that loads schemas chosen at run time gives a build packages as files:

<!-- rule: packages.explicit.accepted -->
<!-- rule: packages.explicit.folder-children -->
<!-- rule: packages.explicit.directory-wins -->
<!-- rule: packages.explicit.folder-no-override -->
- a package's directory, or a folder whose subdirectories with a `package.haus` are packages. A subdirectory of such a folder whose manifest can't be read or breaks the requirements of core §13.3 is skipped, not rejected, and named when an import isn't found, by the folder's last name and its own (`schemas/broken`), however the folder was given: the folder's last name is the last name of its real path (`./schemas/` and a link to `schemas` are both `schemas`; for `.`, the current directory's own name). A subdirectory whose `package.json` gives another version than its manifest ("Package versions", §4) is skipped the same way. A package given by its directory with such a manifest is rejected, with such a version `package-version`. Tools and runtime loaders MUST accept these; a code generator whose output uses the packages' own generated code takes them as its language's libraries instead (§3, "Cargo"). A package given by its directory is used instead of one with the same name found in a folder. A package found in a folder replaces none: if a package given as a value has its name and other files, the schema has two packages with one name (core §13.3), as it has for a value and a package given by its directory.

<!-- rule: packages.explicit.file-tree -->
A package given explicitly is a directory on disk, or a read-only tree of files that code provides, such as a Go `fs.FS`, a Swift `Bundle`, classpath resources on the JVM or a Python `importlib.resources` `Traversable`. A tree is a package under the same requirements as a directory: its `package.haus` and `schema.haus`, the version check, the limits, exact names, and no links (a tree that can hold links follows none of them).
<!-- rule: packages.explicit.tree-wins -->
A package given as a tree is used instead of one with its name found in a folder, as a package given by its directory is. How to publish a schema package for each language is documentation, not specification.

**A package as the entry file.** A build whose entry file is a package's `schema.haus` builds that package, as when it is imported (core §13.3, "Identity"): its types have the package's ids, it imports no files, and a package given with its name is the same package or a second one (§3, "One package per name").

<!-- rule: packages.read.separate -->
**Reading is separate from compiling.** Reading a package's directory, a folder or a file tree is the only step of the package layer that touches files: it applies the requirements on a package's files (core §13.3, "Files read", "Spelling" and "Files and limits"; the version check of §4) and gives package values (§3). A compile takes package values only, and reads no file. A binding MAY offer one call that reads and then compiles, as a composition of the two.

<!-- rule: packages.read.lazy -->
Such a call MUST read lazily, so that which schemas compile doesn't depend on the binding: it reads the manifests of the packages it is given when it starts (they give the packages' names, and a folder's subdirectories are skipped or kept by them), with the `package.json` beside the manifest of each package given by its directory or as a tree (another version there is `package-version`, whether an import reaches the package or not), and the other files of a package (its `schema.haus`, the `package.json` of a folder's subdirectory) only when the compile needs them: when an import reaches the package, or when the package is compared byte for byte with another of its name (§3), as a copy of an official package always is. Such a call checks a folder subdirectory's `package.json` before treating that subdirectory as a duplicate of another package of its name or loading it on import, skipping the subdirectory if its version differs, so that it agrees with reading first and compiling then. It reports what reading first and compiling would, except the errors of files it never needed: a package that no import reaches and nothing is compared with may have a `schema.haus` that is a link or too large, and the call doesn't report it. Each file is still read at most once (core §13.3), and the limit on all the files of a build together counts the files it reads. Reading a folder on its own, without compiling, reads every package of it, and that limit then holds for the whole folder.

<!-- rule: packages.tools.given-only -->
**Tools.** Tools that check or edit schemas without a program to give them packages, such as a command-line tool or an editor extension, have the official packages built in (§3) and take every other package from directories given to them explicitly (a command-line option, an editor's settings), which are not searched for. They follow §2 as libraries do: an import of a package that isn't built in nor given is `import-not-found`, and its message SHOULD say how to give the package.

## 3. Packages as values

<!-- rule: packages.values.bundle -->
A **package value** holds a package's manifest text and its schema text. A library that publishes a schema package for a language exports one, a **bundle**, which also holds the bundles of the packages its schema imports (its direct dependencies, which the library gets through its language's own imports). A schema names a bundle's package by its manifest's name, as any package: `import @acme/orders (Order)`. A program gives a compile the bundles it imported; the binding collects them with the bundles they hold.

<!-- rule: packages.values.checks -->
A package value is checked as a package read from a directory is, except for what concerns files: its manifest (core §13.3: one record, `name`, `version`, at most 64 KiB), its schema text's limit, the limit on all the texts of a build together, the requirements on imports (the manifest's name is the name imported, the major version, a package's schema imports no files, no cycles), and one package per name (below). Their texts are untrusted input, as files are.

<!-- rule: packages.values.plain-data -->
A program MAY make package values from plain data it has from anywhere, a file, a database, a URL or memory: a manifest text and a schema text (`Package.make({ manifest, schema })` in TypeScript, the same in each language's idiom). Such a value has the checks above and none of the files' (links, regular files).

<!-- rule: packages.values.version -->
A package value's version is its manifest's `version`. The version of the library that carries it doesn't count, and no package manager gives it another, so `package-version` (§4) is not checked on values. A publisher checks that a library's bundle holds the manifest and schema of the package's source with `haus package check`.

<!-- rule: packages.duplicates.eager -->
**One package per name.** Two packages with one name given to a compile, as values (bundles and the bundles they hold included), by their directories or found in folders, are `duplicate-package`, unless their manifest and schema texts are byte for byte the same and their imports reach the same packages (core §13.3); a package given by its directory or as a tree is used instead of one found in a folder (§2), and is no duplicate of it. This is checked when the compile starts, on every package given, whether a schema imports the name or not, as for a copy of an official package (below). The packages given are the program's configuration, so a mistake in it fails every compile, not only those that import the name: the result doesn't depend on which schema is compiled, and a clash is found when it is made, not when a later schema first imports the package. The error has no place; its message names the package and where each copy was given.

**The official packages.**

<!-- rule: packages.official.built-in -->
The official packages (`@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net`, core §13) are built into every schema binding's library, their rules with them (they are in their schemas, §6), and are part of every compile: a schema imports them by name, and nothing gives them to the build. Their texts are byte for byte the files of [`../extensions`](../extensions) at the version the library ships. In Rust they are crates of their own instead ("Cargo", below), which a program adds as dependencies.

<!-- rule: packages.official.not-replaced -->
An official package can't be replaced. A package given to a compile with an official package's name, as a value, by its directory or found in a folder, MUST be byte for byte the built-in one, its manifest and its schema, else `duplicate-package`, whether a schema imports it or not. So a vendored or modified copy can't change the official types or their rules, and a library's own release doesn't decide which version of an official package a program uses.

<!-- rule: packages.official.scope-reserved -->
The scope `@haus-fmt/` is reserved for the official packages (core §13.3, `name`). A package given whose name starts with `@haus-fmt/` and is not the name of an official package built into the binding (`@haus-fmt/uuid`, `@haus-fmt/money2`) breaks the rules of a manifest's `name`: as a value, in a bundle or by its directory it is `package-manifest`, whether a schema imports it or not; in a folder it is skipped, as any subdirectory whose manifest breaks them (§2). So no package can pass for an official one, also in a binding that ships fewer official packages than a later release.

<!-- rule: packages.official.not-in-bundles -->
A bundle never carries an official package: a library whose schema imports one refers to it by name, and the built-in one is used.

<!-- rule: packages.cargo.direct-dependencies -->
**Cargo.** In Rust, a schema package published as a crate is its package value: the crate has a build script that tells Cargo where its directory is (`haus_build::package()`, through the crate's `links` metadata), and Cargo passes that only to the crates that depend on it directly (`DEP_<LINKS>_HAUS_PACKAGE`): a crate's own files import its direct dependencies, the dependencies' graph is passed on by each package crate for the packages they import, and nothing is searched. This is Rust's own import of a library: Cargo resolves the crates when it builds, and checks each crate's version range. The official packages are the crates `haus-fmt-money`, `haus-fmt-geo` and `haus-fmt-net`. The version checked is the crate's package version (§4). A build script's build has the crate's directory (`CARGO_MANIFEST_DIR`) as its root by default (core §13.3, "The root"), for a schema inside the crate, rather than the schema's own directory: a crate's schemas share files across its folders, and not with other crates. Code generators of other languages that build with Cargo do the same (`haus-build` for Roc).

## 4. Manifests and package versions

<!-- rule: packages.manifest.other-fields-ignored -->
A manifest's fields other than `name` and `version` (core §13.3) are ignored, so later versions of this document can add some (for example, a minimum core `haus` version or a default schema `edition`). The one exception is the field `rules` of draft 0.2: a manifest that has it is `package-manifest`, since rules are written in the package's `schema.haus` ([`rules.md`](rules.md)) and a package that still lists them would otherwise load with its rules unchecked. It is reported when an import reaches the package: given or found in a folder and never imported, the package is no error for it (§2).

<!-- rule: packages.version.check-manager -->
**Package versions** (`package-version`): where a package read from files comes with a version of its package manager, implementations MUST check that it equals the manifest's `version`: the `version` of a `package.json` beside the package's `package.haus`, or Cargo's package version of a package crate (§3). The check catches publishing mistakes and doesn't change what a schema means. A package value has no such version (§3).
<!-- rule: packages.version.explicit-too -->
This holds for packages given explicitly: an implementation that finds a version next to the manifest (the `version` of a `package.json` beside the `package.haus`) checks it, and reports `package-version` when it differs for a package given by its directory; a subdirectory of a folder with such a version is skipped (§2).
<!-- rule: packages.version.explicit-unreadable -->
A `package.json` beside a package given explicitly is read leniently, by every implementation: only to catch a version that differs. One that can't be read (a symbolic link or not a regular file, larger than 1 MiB, not JSON) is ignored: it gives no version, and is no error. This holds for a package given by its directory, and for each package of a folder when the folder is read.

<!-- rule: packages.package-json.invalid -->
A `package.json` that isn't valid JSON, or isn't an object, gives no version to check. Its `version` is checked only when it is a string.

## 5. Distribution

There is no haus registry. Authors publish a schema package however their users install dependencies, as a library of each language its users write (a bundle, §3) or as files that programs read: language registries (npm, crates.io, PyPI, …), private registries, git dependencies, workspaces, or copies in the project (vendored, still imported by name). The official packages are built into every binding (§3) and are not published on their own, except as Rust crates.

The reasons:

- Package managers already provide hosting, mirrors, lock files, hashes, authentication and private registries.
- A haus registry would be one more service to run and one more point of failure for every build.
- Types are identified by manifest names (`@haus-fmt/money@1#Money`), not by a registry, so a registry or a catalog can be added later without breaking anything; removing one could not be done the same way.

What this means for users:

<!-- rule: packages.publishing.owned-names -->
- **Names are claims.** A manifest name doesn't prove who wrote a package: trust comes from the dependency the application chose to add. Scopes make names reliable on npm, and less so on registries with unscoped names. `@haus-fmt/` is reserved: every binding refuses a package of that scope that isn't built in (§3), and on npm the `@haus-fmt` scope enforces it too. Organisations SHOULD use a name they own: their domain or their code hosting organisation.
  <!-- rule: packages.publishing.no-install-scripts -->
- **No install scripts.** A schema package is data, its rules included (§6), and MUST NOT need code to install, such as npm `postinstall`. Codecs that a library ships beside a package are code, and are trusted like any other library.
  <!-- rule: packages.publishing.one-source -->
- **Copies in several languages.** A package published to several registries SHOULD be published from one source, so that equal versions have equal files; `haus package check` checks each library's bundle against it.
  <!-- rule: packages.npm.peer-dependencies -->
- **One copy per build.** On npm, a library that exports a bundle SHOULD declare the libraries of the schema packages its schema imports as `peerDependencies`, so that npm installs one copy for the whole application or reports a conflict when installing, as Cargo does.
- **Discovery.** There is no index. The official packages are listed in [`../extensions`](../extensions).

## 6. Packages' rules

<!-- rule: packages.rules.checked-by-binding -->
A package's rules are written in its `schema.haus`, beside its types, in the rule language ([`rules.md`](rules.md)), as in any schema file, and meet the four requirements of core §13.1. They are part of the package's schema text: the byte-for-byte checks of §3 cover them, and a copy whose rules differ is another package. Every schema binding checks them, always, as it checks the rules of every schema it loads ([`rules.md`](rules.md) §9): on every value of a type with a rule that it decodes or encodes, in a check-only mode and in schema-based JSON too, with no codec needed and whatever codecs the application sets. A program can't turn a package's rule off, replace it, or give a package's type a rule of its own: an application that wants another definition of a type, or a preference of its own, writes its own type with its own rule ([`rules.md`](rules.md) §2.1), or checks its values after decoding.

## 7. Codecs

A codec chooses the host type of a named type, selected by the type's id (core §13.4). It runs after the type's schema is checked, its rule included, and can reject more values, never fewer; it carries no rule of its own. This section says how a program sets codecs, and what a binding reports about them.

<!-- rule: codecs.api.one-per-id -->
**One codec per id.** An application sets at most one codec per id: a binding given two for one id rejects them, as a mistake of its configuration (not of the data, so with no code of core §17).

<!-- rule: codecs.api.no-codec-types -->
**A codec for a type that can't have one.** Codecs are for named types without parameters (core §13.4). A codec set for the id of a type that can't have one never runs: a generic type (`@acme/lib@1#Pair`, `prelude#Maybe`) or a `Stream` definition (`./app#Log` for `type Log = Stream Entry` in `app.schema.haus`). A binding rejects it as a mistake of its configuration, as it rejects two codecs for one id, with no code, and its message says why: `Log is a Stream: set the codec for Entry`.

<!-- rule: codecs.unused.warning -->
**A codec that matches no type.** A codec set for an id that no type has never runs, and the values it was meant to check pass: a typo, or `@haus-fmt/money@2#Money` when the schema imports major 1. So a schema binding SHOULD report the warning `unused-codec` for a codec whose id is no type of the prelude or a standard module, nor of the schema's files and the packages they import. The test is whether a type has the id, not whether a value of the type can occur: a type that the schema only spreads (core §14) is a type of the schema, so a codec for it is no `unused-codec`, although it runs on no value where the type is only spread (core §13.4). It is reported where the binding learns which codecs are set (when a set of codecs is built, a schema is compiled with them, or decoding starts), once per id, at no place, through the channel of its other schema warnings (`unknown-attribute`, `deprecated`, `no-json-form`); its message names the id. It MAY also be reported on request, through a function of the binding's that the application calls with its codecs and its schema, once per id, at no place: a binding whose codecs aren't bound to a schema (they are given to each decode) has no other place to report it. A binding MAY reject such a codec instead, as a mistake of its configuration, and MAY leave out codecs that a library ships as a set when the application passes the whole set.
