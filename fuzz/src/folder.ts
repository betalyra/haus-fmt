/** The folder a fuzzer writes its cases to: two runs in one would read each other's cases, and report differences that aren't there. */
import { mkdirSync, readFileSync, unlinkSync, writeFileSync } from "node:fs"
import { join } from "node:path"

const alive = (pid: number): boolean => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return (e as NodeJS.ErrnoException).code === "EPERM"
  }
}

/** Makes `dir`, for this process alone until it ends. */
export function claimFolder(dir: string): void {
  mkdirSync(dir, { recursive: true })
  const mark = join(dir, ".running")
  try {
    writeFileSync(mark, String(process.pid), { flag: "wx" })
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e
    const other = Number(readFileSync(mark, "utf8"))
    if (other === process.pid) return
    if (alive(other)) throw new Error(`${dir} is in use by another run (process ${other}): give this one a folder of its own with --out`)
    writeFileSync(mark, String(process.pid))
  }
  process.on("exit", () => unlinkSync(mark))
}
