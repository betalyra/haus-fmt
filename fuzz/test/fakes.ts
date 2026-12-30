/** A small mode, even or not, and runners for it that are broken in one way each. They are shell scripts, which start fast. */
import { Array, Duration, Option, Record } from "effect"
import { timeLine } from "../src/modes/time-runners.ts"
import { always, onlyJudge } from "../src/programs.ts"
import { type Mode, NO_MORE, type Settings } from "../src/run/fuzz.ts"
import { Input } from "../src/run/input.ts"
import type { Limits, Runner } from "../src/run/runner.ts"

/** The right answers for the file of cases, `$1`. */
const GOOD = `awk '{ print ($1 % 2 == 0) ? "ok" : "no" }' "$1"`
/** The right answers, but with `line` for 7. */
const at7 = (line: string) => `awk '$1 == 7 { print "${line}"; next } { print ($1 % 2 == 0) ? "ok" : "no" }' "$1"`
const HAS_7 = `grep -qx 7 "$1"`
/** The pids of the runner and of its child, which would live for long, go to `$1.pids`. */
const CHILD = `sleep 1000 > /dev/null 2>&1 & echo "$$ $!" > "$1.pids"`

const SCRIPTS = {
  none: GOOD,
  // Answers.
  "wrong on 7": at7("ok"),
  "wrong on 107": `awk '{ print ($1 % 2 == 0 || $1 == 107) ? "ok" : "no" }' "$1"`,
  "wrong above 20": `awk '{ print ($1 % 2 == 0 || $1 > 20) ? "ok" : "no" }' "$1"`,
  "error text on 7": at7("error: cannot open file"),
  "two lines swapped": `${GOOD} | awk 'NR == 1 { first = $0; next } NR == 2 { print; print first; next } { print } END { if (NR == 1) print first }'`,
  // Output.
  "a line too few": `${GOOD} | tail -n +2`,
  "a line too many": `${GOOD}; echo ok`,
  "an empty line": `echo; ${GOOD}`,
  "no end of line": `${GOOD} | tail -n +2; printf ok`,
  "not UTF-8": `printf '\\377\\n'`,
  "says nothing": ":",
  "prints forever": "yes",
  // Ends.
  "exits 1 on 7": `${HAS_7} && exit 1; ${GOOD}`,
  "killed on 7": `${HAS_7} && kill -9 $$; ${GOOD}`,
  "hangs on 7": `${HAS_7} && sleep 1000; ${GOOD}`,
  "exits 1 in a batch": `[ "$(wc -l < "$1")" -gt 10 ] && exit 1; ${GOOD}`,
  "exits 1 always": "echo no such library >&2; exit 1",
  "exits 1 after its answers": `${GOOD}; exit 1`,
  "ignores SIGTERM and hangs": `trap '' TERM INT HUP; ${CHILD}; while :; do sleep 1; done`,
  // Children.
  "hangs with a child": `${CHILD}; wait`,
  "leaves a child": `${CHILD}; ${GOOD}`,
  "leaves a child that holds its output": `sleep 1000 & ${GOOD}`,
} as const
export type Fault = keyof typeof SCRIPTS
export const FAULTS: ReadonlyArray<Fault> = Record.keys(SCRIPTS)

const LIMITS: Limits = { time: () => Duration.seconds(20), outputBytes: 1_000_000, failedRuns: 20, hanging: Duration.seconds(60) }

const program = (fault: Fault) => ({ program: "/bin/sh", args: ["-c", SCRIPTS[fault], "fake"] })
export const command = (fault: Fault, file: string) => ({ ...program(fault), args: Array.append(program(fault).args, file) })

const asks = always(Input.Lines({ line: (n: number) => `${n}` }), { args: (path) => Array.of(path), read: timeLine })

export const runner = (name: string, fault: Fault, limits: Partial<Limits> = {}): Runner<number> => ({
  name,
  program: program(fault),
  files: ["/bin/sh"],
  asks,
  limits: { ...LIMITS, ...limits },
})
export const lean = (fault: Fault = "none") => onlyJudge(runner("lean", fault))

/** 0, 1, 2, …: even or not? */
export const numbers: Mode<number> = {
  name: "even",
  listed: [],
  random: () => Array.range(0, 1000),
  show: (n) => `number ${n}`,
  kind: () => "number",
  again: Array.of,
  ...NO_MORE,
  smaller: (n) => Option.match(Option.liftPredicate(n, (m) => m > 0), { onNone: () => [], onSome: (m) => Array.range(0, m - 1) }),
}

export const settings: Settings = { seed: 1, count: 40, batch: 40, jobs: 2, shrinking: Duration.seconds(30) }
