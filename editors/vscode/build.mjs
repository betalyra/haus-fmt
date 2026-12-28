// Bundles the extension client and the language server into dist/.
// The server (typescript/packages/language-server) and the haus parser in it come straight from their TypeScript
// sources; what the server imports from npm comes from this folder's node_modules, so only this folder is installed.
import * as esbuild from "esbuild"
import { fileURLToPath } from "node:url"

const server = fileURLToPath(new URL("../../typescript/packages/language-server/src/", import.meta.url))
const haus = fileURLToPath(new URL("../../typescript/packages/haus/src/haus.ts", import.meta.url))
const hausInternal = fileURLToPath(new URL("../../typescript/packages/haus/src/index.ts", import.meta.url))
const hausNode = fileURLToPath(new URL("../../typescript/packages/haus/src/node.ts", import.meta.url))
// --production (run by `vsce package` / `vsce publish`) minifies and drops source maps.
const production = process.argv.includes("--production")
const options = {
  bundle: true,
  platform: "node",
  target: "node20",
  format: "cjs",
  minify: production,
  sourcemap: !production,
  external: ["vscode"],
  alias: { "@haus-fmt/haus/node": hausNode, "@haus-fmt/haus/internal": hausInternal, "@haus-fmt/haus": haus, "@haus-fmt/language-server/protocol": `${server}protocol.ts` },
  nodePaths: [fileURLToPath(new URL("node_modules", import.meta.url))],
  logLevel: "info",
}
const builds = [
  { ...options, entryPoints: ["src/extension.ts"], outfile: "dist/extension.js" },
  { ...options, entryPoints: [`${server}main.ts`], outfile: "dist/server.js" },
]
if (process.argv.includes("--watch")) {
  for (const b of builds) await (await esbuild.context(b)).watch()
} else {
  await Promise.all(builds.map((b) => esbuild.build(b)))
}
