/**
 * A runner whose cost is broken on purpose, to test the cost modes of the new fuzzer (../next/src/cost): it runs a real
 * runner, whose answers stay right, and takes more time or memory than it should, or ends in another way. The larger the
 * input, the more. broken-table.ts tries every fault, with HAUS_FUZZ_BROKEN set as for broken.ts.
 *
 *   node fuzz/src/broken-cost.ts FAULT PROGRAM [ARG…]
 */
import { spawn, spawnSync } from "node:child_process"
import { appendFileSync, readdirSync, statSync } from "node:fs"
import { join } from "node:path"

const MI = 1 << 20

/** What the runner is given, in bytes: a file, or the files of `DIR 1`. */
function inputBytes(args: readonly string[]): number {
  const [last, dir] = [args.at(-1) ?? "", args.at(-2) ?? ""]
  const size = (path: string): number => (statSync(path).isDirectory() ? readdirSync(path).reduce((sum, name) => sum + size(join(path, name)), 0) : statSync(path).size)
  return size(/^\d+$/.test(last) ? dir : last)
}

/** Takes so many ms of CPU time. */
const burn = (ms: number): void => {
  const start = process.cpuUsage()
  const spent = () => {
    const { user, system } = process.cpuUsage(start)
    return (user + system) / 1000
  }
  while (spent() < ms) for (let i = 0; i < 10_000; i++) Math.sqrt(i)
}
/** Holds so many bytes, all of them touched. */
const hold = (bytes: number): Buffer[] => Array.from({ length: Math.ceil(bytes / MI) }, () => Buffer.alloc(MI, 1))

/** What each does with `x` MiB of input, from so many on. */
const FAULTS: Readonly<Record<string, { readonly from: number; readonly spoil: (x: number) => void }>> = {
  // 94 ms at 256 KiB, 1.5 s at 1 MiB.
  "time-by-the-square": { from: 0.1, spoil: (x) => burn(1500 * x * x) },
  "memory-by-the-square": { from: 0.1, spoil: (x) => void hold(700 * x * x * MI) },
  "a-gigabyte-more": { from: 0.1, spoil: () => void hold(3200 * MI) },
  "crashes-when-large": { from: 0.2, spoil: () => process.exit(1) },
  "hangs-when-large": { from: 0.2, spoil: () => burn(1e9) },
  "says-nothing": { from: 0, spoil: () => process.exit(0) },
}
/** For a reader of standard input: it keeps all that it has read. */
const KEEPS = "keeps-its-input"
export const COST_FAULTS: readonly string[] = [...Object.keys(FAULTS), KEEPS]

function main([fault = "", program = "", ...args]: readonly string[]): void {
  if (!COST_FAULTS.includes(fault)) throw new Error(`unknown fault ${fault} (${COST_FAULTS.join(", ")})`)
  /** Says that the fault was made, for a table that tells "missed" from "never made". */
  const made = () => process.env.HAUS_FUZZ_BROKEN_LOG && appendFileSync(process.env.HAUS_FUZZ_BROKEN_LOG, "1")
  if (fault === KEEPS) {
    const kept: Buffer[] = []
    const real = spawn(program, args, { stdio: ["pipe", "inherit", "inherit"] })
    // It may end before all is read.
    real.stdin.on("error", () => {})
    process.stdin.on("data", (b: Buffer) => {
      kept.push(Buffer.from(b))
      if (!real.stdin.write(b)) {
        process.stdin.pause()
        real.stdin.once("drain", () => process.stdin.resume())
      }
    })
    process.stdin.on("end", () => real.stdin.end())
    real.on("close", (status) => {
      made()
      process.exit(kept.length > 0 ? (status ?? 1) : 1)
    })
    return
  }
  const x = args.at(-1) === "--stream-stdin" ? 1 : inputBytes(args) / MI
  const { from, spoil } = FAULTS[fault]!
  if (x >= from) {
    made()
    spoil(x)
  }
  const real = spawnSync(program, args, { stdio: "inherit" })
  process.exit(real.status ?? 1)
}

if (import.meta.main) main(process.argv.slice(2))
