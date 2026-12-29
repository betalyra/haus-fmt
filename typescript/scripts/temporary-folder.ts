/**
 * Vitest's global setup for every package: the tests' temporary folders go into one of this run, which is deleted at
 * the end, however the tests ended. A test needs no cleaning of its own: `mkdtempSync(join(tmpdir(), "name-"))` is enough.
 */
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

export default function setup(): () => void {
  const folder = mkdtempSync(join(tmpdir(), "haus-tests-"))
  // What `tmpdir()` reads, on Unix and on Windows: the workers start with this process's environment.
  Object.assign(process.env, { TMPDIR: folder, TEMP: folder, TMP: folder })
  return () => rmSync(folder, { recursive: true, force: true, maxRetries: 3 })
}
