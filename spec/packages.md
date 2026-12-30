# haus packages — draft 0.4

How a schema gets the types of a package, in short:

- **Imports name a package**, never a place: `import @acme/orders (Order)`.
- **You say where packages are.** Nothing is searched for, installed or downloaded (§2).
- **The official packages** `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net` come with every library (§3).
- **A package brings its rules**, and every library checks them, always (§6).

This document is a companion to the specification, [`README.md`](README.md),
which it calls "the core". References such as "core §13.3" are to sections of
the core; the others are to this document. "MUST", "SHOULD" and "MAY" are used
as in RFC 2119.

**What is where:**

| Topic | Document |
|---|---|
| What a package is, its `name` and `version`, the ids of its types, what imports may do, when a version is major | core §13.3 |
| Where an import's package comes from, what a build checks on the way, how codecs are set | this document |
| The language that rules are written in | [`rules.md`](rules.md) |

## 1. Versions

This document has its own version. Versions 0.x are drafts: anything may still
change, also after the core's 1.0.

- **An implementation states both versions:** "haus 1.0, packages 0.4" (core
  §10). The package layer's stands in its documentation at least; a function
  of its API that gives the core's version need not give this one.
- **Error codes** are the core's (core §17).
- **The places of errors** that this document defines (`duplicate-package`, a
  manifest's errors) are informative, as the places of errors in schema files
  are (core §8).

What each draft changed is [at the end](#changes).

## 2. Where packages come from

Resolution follows five principles, and the requirements below apply them:

<!-- rule: packages.principles.own-files -->
1. **Own files only.** A build reads only a package's own files, and those are plain files, never links.
   <!-- rule: packages.principles.declared-places -->
2. **Declared places only.** Packages are found only where the build declared them, never because something happens to be nearby or in a shared place.
   <!-- rule: packages.principles.no-silent-sharing -->
3. **No shared names.** Two different packages never share a name silently.
   <!-- rule: packages.principles.bounded-work -->
4. **Bounded work.** Sizes, the number of files, their bytes together, each file read once and each directory listed once.
   <!-- rule: packages.principles.escaped-text -->
5. **Escaped text.** Text from files is never repeated unescaped.

### Given, never searched for

<!-- rule: packages.lookup.given-only -->
A build has the packages it is given, and looks for none: where packages come from is part of the security model (core §9.2). It MUST take them only from:

- **the official packages** built into the implementation (§3);
- **values** that the program gives it (§3), such as the bundle of a library that the program imported with its language's own imports;
- **directories** given to it explicitly (below).

<!-- rule: packages.lookup.no-search -->
No implementation searches for packages, neither a library nor a tool. None looks:

- where a package manager installs (such as `node_modules` for npm);
- in a package manager's cache;
- in a directory above the schema, also when one is next to its files.

A package that a package manager installs reaches a build in one of two ways: as the library that carries it, which the program imports and passes as a value (§3), or as a directory that the program gives. A build system that hands a library's files to the libraries that depend on it directly gives a package too: it isn't searched for.

<!-- rule: packages.lookup.never-global -->
So packages never come from global or environment-wide locations (a folder for all projects, a search path in the environment, a shared cache), and never from the network.

### Packages read from directories

A program that loads schemas chosen at run time gives a build packages as files:

<!-- rule: packages.explicit.accepted -->
- **A package's directory,** or **a folder** whose subdirectories with a `package.haus` are packages. Tools and runtime loaders MUST accept these. A code generator whose output uses the packages' own generated code MAY take them as its language's libraries instead.
  <!-- rule: packages.explicit.folder-children -->
- **A broken manifest** can't be read or breaks the requirements of core §13.3. In a folder, that subdirectory is skipped, not rejected. When an import isn't found, the message names it by the folder's last name and its own (`schemas/broken`), however the folder was given: the folder's last name is the last name of its real path (`./schemas/` and a link to `schemas` are both `schemas`; for `.`, the current directory's own name). A package given by its directory with such a manifest is rejected.
  <!-- rule: packages.explicit.directory-wins -->
- **A directory wins over a folder.** A package given by its directory is used instead of one with the same name found in a folder.
  <!-- rule: packages.explicit.folder-no-override -->
- **A folder replaces nothing.** If a package given as a value has the name of one found in a folder and other files, the schema has two packages with one name (core §13.3), as it has for a value and a package given by its directory.

<!-- rule: packages.explicit.file-tree -->
**File trees.** A package given explicitly is a directory on disk, or a read-only tree of files that code provides, such as a Go `fs.FS`, a Swift `Bundle`, classpath resources on the JVM or a Python `importlib.resources` `Traversable`. A tree is a package under the same requirements as a directory: its `package.haus` and `schema.haus`, the limits, exact names, and no links (a tree that can hold links follows none of them).

<!-- rule: packages.explicit.tree-wins -->
A package given as a tree is used instead of one with its name found in a folder, as a package given by its directory is. How to publish a schema package for each language is documentation, not specification.

### A package as the entry file

A build whose entry file is a package's `schema.haus` builds that package, as when it is imported (core §13.3, "Identity"):

- its types have the package's ids;
- it imports no files;
- a package given with its name is the same package or a second one (§3, "One package per name").

<!-- rule: packages.entry.beside-others -->
It counts as a package given by its directory: a copy of its name found in a folder of packages is replaced by it, not a second one. The packages given are compared with each other first, whichever schema is compiled (§3): two copies in folders that differ are `duplicate-package`, also when the entry file's package has their name.

### Limits

<!-- rule: packages.limits.folder-entries -->
A folder of packages has at most 4096 entries by default, else `too-many-files`, checked before the entries are looked at; the user MAY raise it. The core's limits on files and their sizes (core §13.3, "Files and limits") hold for packages too.

### Former names

<!-- rule: packages.moved.names -->
Implementations SHOULD tell users of a former name what to import instead:

| Former name | Import instead | Error |
|---|---|---|
| the module `std/money` | `@haus-fmt/money` | `unknown-module` |
| the package `@haus-fmt/uuid`, when no package of that name is given to the build | `std/uuid` | `import-not-found` |

### Reading is separate from compiling

<!-- rule: packages.read.separate -->
- **Reading** a package's directory, a folder or a file tree is the only step of the package layer that touches files. It applies the requirements on a package's files (core §13.3, "Files read", "Spelling" and "Files and limits") and gives package values (§3).
- **Compiling** takes package values only, and reads no file.

A binding MAY offer one call that reads and then compiles, as a composition of the two.

<!-- rule: packages.read.lazy -->
Such a call MUST read lazily, so that which schemas compile doesn't depend on the binding:

- **At the start** it reads the manifests of the packages it is given: they give the packages' names, and a folder's subdirectories are skipped or kept by them.
- **A package's `schema.haus`** it reads only when the compile needs it: when an import reaches the package, or when the package is compared byte for byte with another of its name (§3), as a copy of an official package always is.
- **It reports** what reading first and compiling would, except the errors of files it never needed: a package that no import reaches and nothing is compared with may have a `schema.haus` that is a link or too large, and the call doesn't report it.
- **Each file** is still read at most once (core §13.3), and the limit on all the files of a build together counts the files it reads.

Reading a folder on its own, without compiling, reads every package of it, and that limit then holds for the whole folder.

### Tools

<!-- rule: packages.tools.given-only -->
A command-line tool or an editor extension checks or edits schemas without a program to give it packages. Such tools:

- have the official packages built in (§3);
- take every other package from directories given to them explicitly (a command-line option, an editor's settings), and search for none;
- follow §2 as libraries do: an import of a package that isn't built in nor given is `import-not-found`, and its message SHOULD say how to give the package.

## 3. Packages as values

<!-- rule: packages.values.bundle -->
A **package value** holds a package's manifest text and its schema text. A library that publishes a schema package for a language exports one, a **bundle**. A bundle also holds the bundles of the packages its schema imports: its direct dependencies, which the library gets through its language's own imports.

A schema names a bundle's package by its manifest's name, as any package: `import @acme/orders (Order)`. A program gives a compile the bundles it imported; the binding collects them with the bundles they hold.

### What is checked

<!-- rule: packages.values.checks -->
A package value is checked as a package read from a directory is, except for what concerns files. Its texts are untrusted input, as files are:

- **its manifest:** one record, `name`, `version`, at most 64 KiB (core §13.3);
- **the limits:** its schema text's, and the one on all the texts of a build together;
- **its imports:** the manifest's name is the name imported, the major version, a package's schema imports no files, no cycles;
- **its name:** one package per name (below).

<!-- rule: packages.values.plain-data -->
**From plain data.** A program MAY make package values from data it has from anywhere, a file, a database, a URL or memory: a manifest text and a schema text (such as `Package.make({ manifest, schema })` in TypeScript). Such a value has the checks above and none of the files' (links, regular files).

<!-- rule: packages.values.version -->
**The version** of a package is its manifest's `version`, however the package is given. The version of a library that carries it doesn't count, nor does any other file beside its manifest.

### One package per name

<!-- rule: packages.duplicates.eager -->
Two packages with one name given to a compile are `duplicate-package`, however they are given: as values (bundles and the bundles they hold included), by their directories or found in folders.

- **Not a duplicate:** two copies whose manifest and schema texts are byte for byte the same and whose imports reach the same packages (core §13.3). Nor is a package given by its directory or as a tree a duplicate of one found in a folder: it is used instead (§2).
- **Checked at the start** of the compile, on every package given, whether a schema imports the name or not, as for a copy of an official package (below).
- **The error** has no place; its message names the package and where each copy was given.

The packages given are the program's configuration, so a mistake in it fails every compile, not only those that import the name. The result doesn't depend on which schema is compiled, and a clash is found when it is made, not when a later schema first imports the package.

### The official packages

<!-- rule: packages.official.built-in -->
**Built in.** The official packages (`@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net`, core §13) belong to every schema binding, their rules with them (they are in their schemas, §6), and are part of every compile: a schema imports them by name, and nothing gives them to the build. Their texts are byte for byte the files of [`../extensions`](../extensions) at the version the library ships. A binding has them in its library or, where the build of its language needs it, in libraries of their own, which a program adds as dependencies: they are never searched for or fetched.

<!-- rule: packages.official.not-replaced -->
**Not replaceable.** A package given to a compile with an official package's name, as a value, by its directory or found in a folder, MUST be byte for byte the built-in one, its manifest and its schema, else `duplicate-package`, whether a schema imports it or not. So a vendored or modified copy can't change the official types or their rules, and a library's own release doesn't decide which version of an official package a program uses.

<!-- rule: packages.official.scope-reserved -->
**A reserved scope.** `@haus-fmt/` is reserved for the official packages (core §13.3, `name`). A package given whose name starts with `@haus-fmt/` and is not the name of an official package built into the binding (`@haus-fmt/uuid`, `@haus-fmt/money2`) breaks the rules of a manifest's `name`:

- as a value, in a bundle or by its directory it is `package-manifest`, whether a schema imports it or not;
- in a folder it is skipped, as any subdirectory whose manifest breaks them (§2).

So no package can pass for an official one, also in a binding that ships fewer official packages than a later release.

<!-- rule: packages.official.not-in-bundles -->
**Not in bundles.** A bundle never carries an official package: a library whose schema imports one refers to it by name, and the built-in one is used.

### Direct dependencies

<!-- rule: packages.values.direct-dependencies -->
Where a build system gives packages to a build, the files of a library import only packages of the libraries it depends on directly; those that these packages import in turn are given along with them, and nothing is searched.

## 4. Manifests

<!-- rule: packages.manifest.other-fields-ignored -->
A manifest's fields other than `name` and `version` (core §13.3) are ignored, so later versions of this document can add some (for example, a minimum core `haus` version or a default schema `edition`).

**One exception:** a manifest that has the field `rules` of draft 0.2 is `package-manifest`. Rules are written in the package's `schema.haus` ([`rules.md`](rules.md)), and a package that still lists them would otherwise load with its rules unchecked. Unlike the other mistakes of a manifest (§2), it is reported only when an import reaches the package: it neither rejects a package given by its directory at the start nor makes a folder skip it, and a package that is never imported is no error for it.

## 5. Distribution

There is no haus registry. Authors publish a schema package however their users install dependencies:

- **as a library** of each language its users write (a bundle, §3), or **as files** that programs read;
- **through** language registries (such as npm, crates.io and PyPI), private registries, git dependencies, workspaces, or copies in the project (vendored, still imported by name).

The official packages come with every binding (§3).

**Why no registry?**

- Package managers already provide hosting, mirrors, lock files, hashes, authentication and private registries.
- A haus registry would be one more service to run and one more point of failure for every build.
- Types are identified by manifest names (`@haus-fmt/money@1#Money`), not by a registry, so a registry or a catalog can be added later without breaking anything; removing one could not be done the same way.

**What this means for users:**

<!-- rule: packages.publishing.owned-names -->
- **Names are claims.** A manifest name doesn't prove who wrote a package: trust comes from the dependency the application chose to add. `@haus-fmt/` is reserved: every binding refuses a package of that scope that isn't one of its own (§3). Organisations SHOULD use a name they own: their domain or their code hosting organisation.
  <!-- rule: packages.publishing.no-install-scripts -->
- **No install scripts.** A schema package is data, its rules included (§6), and MUST NOT need code to install. Codecs that a library ships beside a package are code, and are trusted like any other library.
  <!-- rule: packages.publishing.one-source -->
- **Copies in several languages.** A package published to several registries SHOULD be published from one source, so that equal versions have equal files; `haus package check` checks each library's bundle against it.
  <!-- rule: packages.publishing.one-copy -->
- **One copy per build.** A library that exports a bundle SHOULD declare the libraries of the schema packages its schema imports so that an application gets one copy of each, or a conflict when it installs them (such as with `peerDependencies` on npm).
- **Discovery.** There is no index. The official packages are listed in [`../extensions`](../extensions).

## 6. Packages' rules

<!-- rule: packages.rules.checked-by-binding -->
A package's rules are written in its `schema.haus`, beside its types, in the rule language ([`rules.md`](rules.md)), as in any schema file, and meet the four requirements of core §13.1.

- **Part of the schema text.** The byte-for-byte checks of §3 cover them, and a copy whose rules differ is another package.
- **Always checked.** Every schema binding checks them as it checks the rules of every schema it loads ([`rules.md`](rules.md) §9): on every value of a type with a rule that it decodes or encodes, in a check-only mode and in schema-based JSON too, with no codec needed and whatever codecs the application sets.
- **Not replaceable.** A program can't turn a package's rule off, replace it, or give a package's type a rule of its own.

An application that wants another definition of a type, or a preference of its own, writes its own type with its own rule ([`rules.md`](rules.md) §2.1), or checks its values after decoding.

## 7. Codecs

A codec chooses the host type of a named type, selected by the type's id (core §13.4). It runs after the type's schema is checked, its rule included, and can reject more values, never fewer; it carries no rule of its own. This section says how a program sets codecs, and what a binding reports about them.

### Mistakes of the configuration

These are the application's mistakes, not the data's, so they have no code of core §17:

<!-- rule: codecs.api.one-per-id -->
- **Two codecs for one id.** An application sets at most one codec per id: a binding given two for one id rejects them.
  <!-- rule: codecs.api.no-codec-types -->
- **A codec for a type that can't have one.** Codecs are for named types without parameters (core §13.4). One set for the id of a generic type (`@acme/lib@1#Pair`, `prelude#Maybe`) or of a `Stream` definition (`./app#Log` for `type Log = Stream Entry` in `app.schema.haus`) never runs. A binding rejects it, and its message says why: `Log is a Stream: set the codec for Entry`.

### A codec that matches no type

<!-- rule: codecs.unused.warning -->
A codec set for an id that no type has never runs, and the values it was meant to check pass: a typo, or `@haus-fmt/money@2#Money` when the schema imports major 1. So a schema binding SHOULD report the warning `unused-codec`.

- **When:** the codec's id is no type of the prelude or a standard module, nor of the schema's files and the packages they import. The test is whether a type has the id, not whether a value of the type can occur: a type that the schema only spreads (core §14) is a type of the schema, so a codec for it is no `unused-codec`, although it runs on no value where the type is only spread (core §13.4).
- **Where:** where the binding learns which codecs are set (when a set of codecs is built, a schema is compiled with them, or decoding starts), once per id, at no place, through the channel of its other schema warnings (`unknown-attribute`, `deprecated`, `no-json-form`). Its message names the id.
- **On request:** it MAY also be reported through a function of the binding's that the application calls with its codecs and its schema, once per id, at no place. A binding whose codecs aren't bound to a schema (they are given to each decode) has no other place to report it.
- **Alternatives:** a binding MAY reject such a codec instead, as a mistake of its configuration, and MAY leave out codecs that a library ships as a set when the application passes the whole set.

## Changes

**Draft 0.4:** nothing depends on a language or a package manager any more. A build reads no file of a package manager, so a version there isn't compared with the manifest's and the code `package-version` is gone (§4). What one language does is in its own documentation, and what is about publishing a package in that of the tool that checks it.

**Draft 0.3:**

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

**Draft 0.2:** packages can be given as values (§3); the official packages are
built into every binding and can't be replaced (§3); no implementation looks
for installed packages any more (§2).
