---
title: Sharing your types
description: Use types in several files of one project, or publish them as a package for others.
---

## Within one project

You don't need a package. Put the types in a file and import it:

```haus-schema title="common.schema.haus"
type Address = { street: String, city: String }
```

```haus-schema title="order.schema.haus"
import ./common (Address)

type Root = { id: Int, deliverTo: Address }
```

To import from a folder above, such as `../shared/common`, name the top folder when you load the schema. It's called the root: `haus.root` in VS Code, `root` in the libraries.

## As a package

A package is a folder with two files:

```haus title="package.haus"
{ name: "@acme/shipping", version: "1.0.0" }
```

```haus-schema title="schema.haus"
type Parcel = { weight: Decimal, tracking: Tracking }

type Tracking = closed < Tracking String >
  by "how Acme numbers its parcels"
  where Tracking(s): s is upper*2 digit*8  otherwise "two letters and eight digits"
  ok  Tracking("DE00471100")
  bad Tracking("4711")
```

Name it after something you own: `@your-company/…` or `@your-github-name/…`, in lowercase.

Check it before you publish:

```sh
haus package check
```

haus has no registry of its own. Publish the folder where your users already get their dependencies: npm, crates.io, PyPI, or a git repository. Keep the version there the same as in `package.haus`.

## Use a package

Import it by name, with a major version if you like:

```haus-schema
import @acme/shipping@1 (Parcel)
```

Then say where it is. haus never searches your computer for packages:

| Where | How |
|---|---|
| Command line | `haus check --package vendor/acme-shipping order.haus` |
| VS Code | `"haus.packages": ["vendor/acme-shipping"]` |
| Your code | your [language's page](/docs/languages) shows it under "Packages" |

## Change it later

People who use your package read data written with older and newer versions. [Evolving your data](/docs/tours/evolving#cheat-sheet) says which changes are safe. Anything else needs a new major version.

Every detail: [Packages](/docs/spec/packages) in the specification, and how to publish for each language in [PUBLISHING.md](https://github.com/betalyra/haus-fmt/blob/main/PUBLISHING.md#a-schema-package-of-your-own).
