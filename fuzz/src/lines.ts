/**
 * Runners that read a FILE of lines, one case each, and print one line per
 * case: the shape of the build, import and string-API fuzzers (build.ts,
 * imports.ts, strings.ts). A runner that crashes or hangs on a batch is run
 * on its halves until the cases that crash it are found; such a case's line
 * is `crash …`.
 */
import { writeFileSync } from "node:fs"
import { eachOutcome } from "./batch.ts"
import { attempted, runProgram, timeoutFor } from "./spawn.ts"

export interface LineRunner {
  readonly name: string
  /** One output line per input line. */
  run(file: string, lines: readonly string[]): string[]
}

/** `program [...args] FILE`, FILE being `file.NAME` with the lines. */
export function external(name: string, program: string, args: readonly string[]): LineRunner {
  const run = (file: string, lines: readonly string[]): string[] =>
    eachOutcome(lines, (some) => {
      const part = `${file}.${name}`
      writeFileSync(part, some.map((l) => l + "\n").join(""))
      return attempted(runProgram(name, program, [...args, part], timeoutFor(some.length)), some.length, (l) => l)
    }, (why) => `crash (${why})`)
  return { name, run }
}

/** A runner in this process: `one` for each line; an exception it throws is a crash. */
export function inProcess(name: string, one: (line: string) => string): LineRunner {
  return {
    name,
    run: (_file, lines) =>
      lines.map((l) => {
        try {
          return one(l).replace(/[\r\n]/g, " ")
        } catch (e) {
          return `crash ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300)
        }
      }),
  }
}
