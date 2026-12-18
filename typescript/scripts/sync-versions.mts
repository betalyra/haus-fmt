// A schema package's version is in several files: package.json (npm, where
// changesets bumps it), package.haus (its identity in every language:
// @haus-fmt/money@1#Money), Cargo.toml and python/pyproject.toml. This copies
// the package.json version into the others; `--check` only reports a mismatch.
// A package without a package.json (@haus-fmt/net: no npm package) has its
// version in package.haus, which is copied into Cargo.toml.
//
//   node scripts/sync-versions.mts [--check]      (from typescript/)
import { readdirSync, readFileSync, writeFileSync, existsSync } from "node:fs"
import { join, resolve } from "node:path"

const extensions = resolve(import.meta.dirname, "../../extensions")
const check = process.argv.includes("--check")

/** Each file with the pattern of its version: the first match is the package's. */
const files: ReadonlyArray<readonly [string, RegExp]> = [
  ["package.haus", /(version:\s*")([^"]*)(")/],
  ["Cargo.toml", /^(version\s*=\s*")([^"]*)(")/m],
  ["python/pyproject.toml", /^(version\s*=\s*")([^"]*)(")/m],
]

/** The package's version: package.json's, else package.haus's; undefined for a directory that is no package. */
function versionOf(dir: string): { readonly version: string; readonly from: string } | undefined {
  if (existsSync(join(dir, "package.json"))) return { version: JSON.parse(readFileSync(join(dir, "package.json"), "utf8")).version, from: "package.json" }
  if (!existsSync(join(dir, "package.haus"))) return undefined
  const version = files[0]![1].exec(readFileSync(join(dir, "package.haus"), "utf8"))?.[2]
  if (version === undefined) throw new Error(`${dir}/package.haus: no version`)
  return { version, from: "package.haus" }
}

let stale = 0
for (const name of readdirSync(extensions)) {
  const dir = join(extensions, name)
  const found = versionOf(dir)
  if (found === undefined) continue
  const { version, from } = found
  for (const [file, pattern] of files) {
    if (file === from) continue
    const path = join(dir, file)
    if (!existsSync(path)) continue
    const text = readFileSync(path, "utf8")
    const current = pattern.exec(text)?.[2]
    if (current === undefined) throw new Error(`${name}/${file}: no version`)
    if (current === version) continue
    stale++
    if (check) console.error(`${name}/${file}: version ${current}, ${from} says ${version}`)
    else writeFileSync(path, text.replace(pattern, `$1${version}$3`))
  }
}
if (check && stale > 0) process.exit(1)
