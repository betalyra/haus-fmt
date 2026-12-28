---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

Reading a schema package reads only its `package.haus` and `schema.haus`. The version of a `package.json` beside them is no longer compared (`haus package check` does that before a package is published), and the seven error codes about publishing are gone from the catalogue: `package-version`, `package-name`, `package-files`, `package-wrapper`, `package-install-script`, `package-crate` and `undeclared-package`. `node_modules` is an ordinary word in a package's name.
