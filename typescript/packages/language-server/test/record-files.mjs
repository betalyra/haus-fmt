/** Loaded before the server (`node --import`): writes the path of each directory it lists and each file it opens to the file OPENED. */
import fs from "node:fs"
import { syncBuiltinESMExports } from "node:module"

const log = fs.openSync(process.env["OPENED"], "a")
for (const name of ["openSync", "opendirSync", "readdirSync", "readFileSync"]) {
  const original = fs[name]
  fs[name] = (path, ...rest) => {
    fs.writeSync(log, `${path}\n`)
    return original(path, ...rest)
  }
}
syncBuiltinESMExports()
