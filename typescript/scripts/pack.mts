// Packs the npm packages of a release into tarballs, for the build job of
// .github/workflows/release.yml (its publishing job uploads them as they are).
//
//   node scripts/pack.mts DIR [--all]      (from typescript/, after a build)
//
// Packs the packages whose version isn't on npm yet; with --all, every one
// (a trial run). Prints a line per tarball, in the order to publish them:
//
//   SHA256 FILE NAME VERSION
import { execFileSync } from "node:child_process"
import { createHash } from "node:crypto"
import { mkdirSync, readdirSync, readFileSync } from "node:fs"
import { join, resolve } from "node:path"

/** The published packages (typescript/packages/), each after the ones it depends on. */
const PACKAGES = ["haus", "effect", "import"]

const root = resolve(import.meta.dirname, "../packages")
const [out, ...flags] = process.argv.slice(2)
if (out === undefined || flags.some((f) => f !== "--all")) throw new Error("usage: node scripts/pack.mts DIR [--all]")
const dir = resolve(out)
mkdirSync(dir, { recursive: true })

const manifest = (name: string) => JSON.parse(readFileSync(join(root, name, "package.json"), "utf8"))
for (const name of readdirSync(root)) {
  if (!PACKAGES.includes(name) && !manifest(name).private) throw new Error(`packages/${name} is public: add it to PACKAGES in scripts/pack.mts`)
}

async function isPublished(name: string, version: string): Promise<boolean> {
  const { status } = await fetch(`https://registry.npmjs.org/${name.replace("/", "%2f")}/${version}`)
  if (status !== 200 && status !== 404) throw new Error(`${name} ${version}: npm answered ${status}`)
  return status === 200
}

for (const folder of PACKAGES) {
  const { name, version } = manifest(folder)
  const published = await isPublished(name, version)
  console.error(`${name} ${version}: ${published ? "on npm already" : "new"}`)
  if (published && !flags.includes("--all")) continue
  // pnpm writes the versions of `workspace:` dependencies into the packed package.json.
  execFileSync("pnpm", ["pack", "--pack-destination", dir], { cwd: join(root, folder), stdio: ["ignore", 2, 2] })
  const file = `${name.replace("@", "").replace("/", "-")}-${version}.tgz`
  const sha256 = createHash("sha256").update(readFileSync(join(dir, file))).digest("hex")
  console.log(`${sha256} ${file} ${name} ${version}`)
}
