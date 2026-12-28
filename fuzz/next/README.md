# The new fuzzer

The differential fuzzer rebuilt with [Effect](https://effect.website), beside the old one ([`../src`](../src),
[`../README.md`](../README.md)), which decides until the two have agreed for a while. It is a development tool of this
repository and never shipped. One mode so far: std/time.

```sh
sh fuzz/build.sh                                       # build the runners
node fuzz/next/src/main.ts --count 200000              # a new seed, printed in the first line
node fuzz/next/src/main.ts --seed 7 --runners rust,go  # Lean always judges
node fuzz/next/src/main.ts --root ../other-checkout    # the runners of another checkout (or HAUS_FUZZ_ROOT)
pnpm --dir typescript --filter haus-fuzz-next test     # also: typecheck, lint
```

Run its scripts through the workspace as above: `pnpm install` inside `fuzz/next` would make an install of its own.

## Four steps

| Step | Type | Where |
|---|---|---|
| Cases | the mode's own | [`src/modes`](src/modes) |
| Answers | `Answer`: accepted, rejected, bad output, no answer (and why), not asked | [`src/core/answer.ts`](src/core/answer.ts), [`lines.ts`](src/core/lines.ts); asked for in [`src/run/runner.ts`](src/run/runner.ts) |
| Verdicts | `Verdict`: agreed (on what, and who), wrong (who, and how), not compared | [`src/core/judge.ts`](src/core/judge.ts) |
| Report | `Report`, and the `Complaint`s that keep it from being green | [`src/core/report.ts`](src/core/report.ts) |

[`src/run/fuzz.ts`](src/run/fuzz.ts) puts them together, for any mode. Start reading there.

What it holds to:

- **Green means compared.** Every runner was compared with Lean on every case, and nothing was found. So answers lost in
  a way that nobody thought of make it red too.
- **A crash never agrees with anything**, and a line that isn't in the protocol is bad output, not a rejection.
- **A failed run is always reported.** The batch is halved to find the case behind it. When all parts pass, the batch
  itself is the finding.
- **"Can't start" isn't "crashed on this case".** A missing file, a program that can't be run, a full disk or a folder
  in use stops the run with one line and exit 1.
- **Nothing stays behind.** Each run of a runner has a limit on time and on output. At its end, whatever the reason, its
  process group is killed with SIGKILL. (Only a SIGKILL to the fuzzer itself can leave a runner behind.)
- **Findings are written when found**, to `failures.txt` in the run's folder, which is locked for one run.
- A runner with 40 failed runs, or 10 minutes in hangs, is stopped. The others go on.

What it can't see: two neighbouring cases exchanged that have the same answer (the runners print no case number), and a
mistake that Lean makes too.

## What is plain and what is Effect

**Plain functions** (`src/core`, `src/modes`): making cases, reading lines, judging, counting, shrinking. They run for
each case, and a random number costs 7 ns plain and 133 ns through Effect. They take data and give data, with Effect's
data modules (`Array`, `Option`, `Match`, …).

**Effect** (`src/run`): all that touches the world, once for each batch. Scopes kill processes and give the folder back,
also on Ctrl-C; a semaphore says how many runners run at once; errors are in the types. `process.ts` is the only file
with Effect's process module, which is marked unstable.

Every tagged type is taken apart with an exhaustive match, so a new kind of answer, failure or finding doesn't compile
until each place handles it. The linter (`effect-tsgo`) has nearly all its rules as errors in
[`tsconfig.json`](tsconfig.json). Off are `missingPipeableSignature` and `apiStabilityLeak`, which are for published
libraries, and three rules for native methods and one for conditions in the old fuzzer's two files that are used here.

## A new mode

1. Write a `Mode` in `src/modes`: `cases`, `write` (a case as one line), `read` (a line as an answer), `show`, `kind`
   (what the report counts it under) and `smaller` (what to try when shrinking; `cuts` does it for texts).
2. List its runners as in [`src/runners.ts`](src/runners.ts), with all files each needs.
3. Test that a seed gives the old mode's cases, by a hash.
4. Add it to [`../src/broken-table.ts`](../src/broken-table.ts): every fault the old mode catches must be caught, and
   the unbroken run must be clean.

## Does it work?

`node fuzz/src/broken-table.ts --modes time,next-time` spoils a runner in some twenty ways and shows what the old and the
new mode catch. [`test/run.test.ts`](test/run.test.ts) does the same without any built runner, with the shell scripts of
[`test/fakes.ts`](test/fakes.ts).
