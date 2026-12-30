# The new fuzzer

The differential fuzzer rebuilt with [Effect](https://effect.website), beside the old one ([`../src`](../src),
[`../README.md`](../README.md)), which decides until the two have agreed for a while. It is a development tool of this
repository and never shipped.

| Mode | The question | Beside the old |
|---|---|---|
| `time` | does a text fit a std/time type? | `../src/time.ts` |
| `parser` | the values of a text, or its error's code and place | `../src/main.ts` |
| `streams` | the same for the stream readers, which get the text in pieces | `../src/main.ts` |
| `canonical` | the canonical form of each value (spec §12) | `../src/main.ts --canonical` |
| `format` | the formatters and value writers in every layout (spec §11) | `../src/main.ts --format` |
| `schema` | values decoded with a type and encoded again (spec §15) | `../src/main.ts --schema` |
| `json` | the JSON forms, written and read, with a schema and without; JSON Lines (spec §16) | `../src/main.ts --json`, the JSON of `../src/limits.ts` |
| `all-errors` | every error and hint of a value or a stream, and the first alone (spec §14) | `../src/main.ts --all-errors` |
| `schema-files` | does a random schema file load, or with which code is it refused (spec §14)? | `../src/main.ts --schema-check` |
| `schema-lists` | the same for every small schema file that the grammar allows, and with one mistake | – |
| `rules` | values of the official schemas: accepted, or which rule rejects them, where, with what message | `../src/rules.ts` (its `--count` is for each of five schemas, here for all) |
| `rule-files` | random files of rules, and what they say to their values | `../src/rule-diff.ts --no-list` |
| `rule-lists` | the same for every small pattern, condition and definition, every operator with every edge number, every limit | `../src/rule-diff.ts --count 0` |
| `hostile` | files of rules that are made to cost much, a batch of each of 25 categories in turn | `../src/rule-diff.ts --hostile` |
| `build` | values built with a binding's constructors, and written (spec §11); and what only a program can do to values | `../src/main.ts --build` |
| `imports` | schema files that import each other, and packages, on disk (spec §13.3) | `../src/main.ts --imports` |
| `strings` | text as the language's own string, also with half a character (spec §4) | `../src/main.ts --strings` |
| `limits` | each limit of spec §7, with limits of a case's own | `../src/limits.ts` (its `--count` is of values, here of cases, some four for a value) |
| `big-limits` | texts around 16 Mi characters, one at a time (`--count 14` is all) | `../src/limits.ts --big` |
| `timing`, `scaling`, `flat`, `worst` | does the cost grow no faster than the input? ([Cost](#cost)) | `../src/timing.ts`, with `--matrix` and `--flat`; `../src/worst.ts` |

`parser`, `streams`, `limits`, `schema-lists`, `rule-lists`, `schema`, `json`, `all-errors`, `build`, `imports` and `strings` begin with a complete list
(`--no-list` leaves it out).

```sh
sh fuzz/build.sh                                       # build the runners
node fuzz/next/src/main.ts time --count 200000             # a new seed, printed in the first line
node fuzz/next/src/main.ts parser --seed 7 --runners rust,go   # Lean always judges
node fuzz/next/src/main.ts streams --root ../other-checkout    # the runners of another checkout (or HAUS_FUZZ_ROOT)
pnpm --dir typescript --filter haus-fuzz-next test     # also: typecheck, lint
```

Run its scripts through the workspace as above: `pnpm install` inside `fuzz/next` would make an install of its own.

## Four steps

| Step | Type | Where |
|---|---|---|
| Cases | the mode's own | [`src/modes`](src/modes) |
| Answers | `Answer`: accepted (with the parts of a result), rejected (with code and place), bad output, contradiction, no answer (and why), not asked, sits out | [`src/core/answer.ts`](src/core/answer.ts), [`lines.ts`](src/core/lines.ts); asked for in [`src/run/runner.ts`](src/run/runner.ts) |
| Verdicts | `Verdict`: agreed (on what, and who), wrong (who, and how), not compared | [`src/core/judge.ts`](src/core/judge.ts) |
| Report | `Report`, and the `Complaint`s that keep it from being green | [`src/core/report.ts`](src/core/report.ts) |

[`src/run/fuzz.ts`](src/run/fuzz.ts) puts them together, for any mode. Start reading there.

What it holds to:

- **Green means compared.** Every runner was compared with Lean on every case it has something for, and nothing was found. So answers lost in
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

## What is right

Lean's answer, always. What a runner accepts, its result, and an error's code and place must be the same. One place is
not compared, that of invalid UTF-8, which is informative (spec §8): [`src/core/place.ts`](src/core/place.ts) knows this,
and nothing else does, but for `strings`, which looks at the place of half a character as the old mode does.

For a stream Lean is asked twice: for the whole text, and as a stream reader. Its two answers must fit each other. They
may differ only when a byte isn't UTF-8: a stream reader comes to the errors of earlier items first (spec §6, "In
order"). There its answer as a stream reader is the right one, where the old fuzzer only asks that the text is rejected.

For the layouts Lean is held to the spec as well: a mode's `laws` name the rules that Lean's own answer breaks, such as a
lost comment ([`src/modes/format-laws.ts`](src/modes/format-laws.ts)). They read the text with the TypeScript binding.

A mode may ask more when it has Lean's answer (`follow`): what Lean makes of a document is formatted again. And a binding
may have nothing for a question, as Rust has no pretty value writer. Its runner's `question` is then none, and it sits the
case out, which the report counts. A runner that sits out everything makes the run red.

Which of several mistakes in a schema file is reported is open (spec §17). A mode says which cases may have several
(`open`), and there only the rejection is compared. The places in schema files are informative (spec §8), so they are left
out where the lines are read. A runner's `about` says what else isn't as it seems: in `limits`, a depth that the binding
doesn't support has to be refused, and that is counted as sitting out, as is a case of the table `SKIPS`; any other `skip`
is bad output. `step-budget` is never an answer.

Random files of rules are also judged by the old fuzzer's second reference ([`../src/rule-ref.ts`](../src/rule-ref.ts)), as a law for Lean.

What it can't see: two neighbouring cases exchanged that have the same answer (the runners print no case number), and a
mistake that Lean makes too.

## Complete lists and the coverage table

[`src/grammar`](src/grammar) makes every text of the grammar with so many tokens. `schema-lists` and `rule-lists` have
the short ones whole, in every run, and take parts of the longer lists by the seed ([`parts.ts`](src/grammar/parts.ts)). What
a case must give is known for most of them, and Lean is held to it. "Every" means up to the number of tokens that the mode
names.

The table ([`src/coverage`](src/coverage)) has a row for each definition of the grammar and each way through it, each error
code, each limit at −1, 0 and +1, and each operator with each kind of operand and edge. The whole lists must reach every
row of the mode's part, or the run is red, but for [`exceptions.ts`](src/coverage/exceptions.ts), which may only get
shorter. Random cases don't count for it, so that no row depends on luck. `limits` must reach the codes that only it can.

**Known differences**, which are found and wait for their repair, are in [`src/known.ts`](src/known.ts), for values and
JSON in [`src/values/known.ts`](src/values/known.ts), and for the modes of the next section in [`src/api/known.ts`](src/api/known.ts): which runners, on which inputs. They are counted and printed, and don't
make a run red. When one no longer differs, a run with the list is red until it is taken out: so take it out together with
the repair.

## Values, JSON and every error

In [`src/values`](src/values). Their random cases are the old modes' byte for byte: a batch of `json` has the old five
kinds, and then JSON Lines, `--count` of each.

**The complete lists.** Every small type that the grammar allows and that loads (190, of up to 5 tokens) with every small
value (158): decoded, encoded, checked and written as JSON. Each of these types also reads all JSON that is written for any
of them. Then the examples of `spec/errors.haus`, which must have their codes; values without a JSON form, also in a
`Secret`; all ways to nest at the depth limit; and 150,000 short JSON texts. `json --quick`, for pull requests, leaves the
texts of three pieces out: the first line of the run says that it has a part of the list, and its last line which.
The generated code of Rust and Roc, and Python's runner, know the checkout's schema files only and sit the small types out.

**The coverage table** ([`src/coverage`](src/coverage)): a run with the lists must reach each code of decoding (`schema`,
`all-errors`) or JSON (`json`) that a text can have.

**Who judges.** Lean, and more than before:

- `schema`: Lean decodes twice, with the types that our script reads from a schema file with the TypeScript binding, as in
  the old mode, and with those that it reads itself (`haus-rulelang`). They must agree on whether the value fits.
- `all-errors`: the old mode doesn't ask Lean. Here errors must be there exactly when Lean has one, and Lean's must be in
  the list. For a stream, Lean reads the items as an array.

What Lean has no word on is **counted apart**, by reason and runner, and never as agreement with Lean:

| | Who says that it is right |
|---|---|
| `schema`, JSON written: another of the value's mistakes than Lean's | TypeScript's check of all errors, else it is wrong |
| `all-errors`: the errors besides Lean's, and the hints | TypeScript's check, as in the old mode |
| JSON read with a schema: another error than Lean's `unexpected-member` | Lean, asked again without that member |
| **a gap:** JSON read, another error at another place than Lean's | nobody. Checked is only that the JSON has such a place, or that the text is no JSON at all |

**Secrets.** The old check that no message shows a part of a `Secret` is here too (`schema`). A message is never printed.

## Built values, files and host strings

In [`src/api`](src/api): what a binding takes that is no text. The random cases are the old modes' byte for byte.

**`build`.** The list has every value of up to four values, every short text as a number, a string, a key and a tag, numbers
at the edges of machine types and limits, and all ways to nest at the depth limit. All bindings build these. Two programs of this
fuzzer ([`typescript.ts`](src/api/typescript.ts), [`host.py`](src/api/host.py)) know more: values with limits of their own,
whose equal parts are one object; parts built with larger limits than the container or the encoder; values that were changed
or contain themselves; objects that are no value; codecs. The other bindings' programs have no line for these, so they sit
them out.

**`imports`.** The list has every graph of up to three files, one of them missing or not, every path of up to three names,
links and roots in every place, packages with every kind of name, version, manifest and copy, and the limits on files. Only
the same two programs are given packages. Each tree is written to a folder of its own under `$TMPDIR`, which the system cleans.

**`strings`.** The list has every text of up to two units, and some of three, over half characters, controls, directions, ends
of lines, quotes and `U+FEFF`, in each place of a text.

**Who judges.** Lean, and what it has no word on is counted apart:

| | Who says that it is right |
|---|---|
| `build`: a value that is a haus text, or self-describing JSON (a bad tag) | Lean builds it with its own constructors ([`lean-built.ts`](src/api/lean-built.ts)): the canonical form and the compact text. The hash is the platform's SHA-256 of Lean's canonical form |
| a value with half a character; a number's text that is no token (`" 1"`, `NaN`) | spec §11: each has a mistake, and `facts` ([`../src/build-gen.ts`](../src/build-gen.ts)) says which |
| a number whose literal is long only as it is written | Lean, after the TypeScript binding normalized it |
| the compact text of a value over the default limits | the canonical form, but for blanks |
| changed and cyclic values, no values, codecs | the spec, case by case ([`host-cases.ts`](src/api/host-cases.ts)): the model has no host objects |
| `imports`: loads or not, the code, the packages | Lean's resolver, on a model of the tree. Nobody checks that the disk is what the model says |
| the names of the entry file's types | the file's text |
| another code than Lean's for a random tree with several mistakes | nobody |
| `strings` without half a character | Lean: values, layout, JSON, code and place |
| with half a character | spec §4: `invalid-utf8`, and if a place is given, that of the first one; in a value `cannot-encode`, in a tag `invalid-tag` |

`facts` is also a law for Lean: what it says of a value's mistakes, Lean must say too.

**Not covered:** pipes and permissions of files (the package suite has them), all texts of a build together (16 MiB), and
packages given as values.

## Limits on time and memory

Every run has a limit on time. The modes of rules, whose files may be made to cost much, and `big-limits` also have one on
memory, 1 GB and 4 GB, for a program and its children (`big-limits` runs one program at a time), read every 25 ms ([`src/run/memory.ts`](src/run/memory.ts)). Where
memory can't be read the run stops. The old rule modes have no such limit.

## Cost

The spec says that work and memory grow in proportion to the input (§7). No other runner's answer shows that, so these
modes, in [`src/cost`](src/cost), have steps of their own: **measurement → judgement of growth → report**.

```sh
node fuzz/next/src/main.ts timing --quick                             # hostile documents that grow, through every runner
node fuzz/next/src/main.ts scaling --strict --runners blood           # the scaling matrix; red also for a known failure that is gone
node fuzz/next/src/main.ts scaling --quick --cells generic/dead       # only the cells whose names start so
node fuzz/next/src/main.ts flat --quick                               # 256 MB through every stream reader
node fuzz/next/src/main.ts worst                                      # time for a step and memory for a character of the dearest inputs
```

The inputs, the way of measuring and the judge are the old fuzzer's ([`../README.md`](../README.md), "Timing" and "The
scaling matrix"), and the old modes run the same code. The judge (`judging` in [`../src/measure.ts`](../src/measure.ts),
`judgingFlat`, `measuring`) runs nothing: it asks for one measurement after the other. So
[`test/cost.test.ts`](test/cost.test.ts) tests it with recorded numbers. One program runs at a time.

| Step | Where |
|---|---|
| Measurement: CPU time, peak memory, limits on both; killed when interrupted | [`src/cost/measuring.ts`](src/cost/measuring.ts) |
| Judgement: fine, too little work to judge, unconfirmed, bad | [`src/cost/judgement.ts`](src/cost/judgement.ts) |
| Report, and what makes it red | [`src/cost/report.ts`](src/cost/report.ts); all together in [`cost.ts`](src/cost/cost.ts) |

**Stricter than the old modes:**

- A run without an answer is always bad: also a hang in a family of `timing`, which the old mode only notes, and a crash when a step is measured again.
- A runner that isn't built stops the run. One without a measured cell, or without a single one that had enough work to judge, makes it red. So a run of a few small cells of a fast runner is red: take larger ones.
- `flat`: a reader too slow for the longest stream is bad, not a warning.
- `worst`: a limit that is reached, a wrong answer and a missing one make the run red. The numbers themselves aren't judged, as nobody has said yet how much is too much.
- After 20 new bad cells of a runner the rest of them isn't measured, and the run says how many are missing.

**Known failures** are the old list, [`../src/known.ts`](../src/known.ts). Before you add one, run the cell alone, twice, on a quiet machine.

**What it can't see:** work that is quadratic but cheap. Copying memory is some 50 GB a second, so a name of 128,000
characters copied twice for each of 8,000 instances adds only 40 ms: the ratio stays under the threshold. And with
`--quick` most cells of the fast runners have too little work to judge: the last line of the report counts them.

`broken-table.ts --modes next-timing,next-scaling,next-flat,next-worst --jobs 1` breaks Go's runner in the ways of
[`../src/broken-cost.ts`](../src/broken-cost.ts): time or memory by the square of the input, a crash or a hang when it is
large, and so on.

## Where it differs from the old modes

- `rules`: the old mode gives the schemas `geo` and `net` the same random numbers, as their names are equally long. Kept, for the same cases.
- `schema-files`: the file before a mistake is a case of its own. The old mode only looks whether all accept it, and says nothing when they differ.
- `rule-files`: Lean's refusals for an ambiguity that the second reference doesn't find aren't looked up again in longer
  texts, nor by TypeScript's witness. The old mode does so, and counts a witness that is none as a finding.
- `hostile`: a run of 100 has all 25 categories; the old one, with its batches of 20, had five.
- `limits`: the old mode counts any `skip` and goes on; here each has to be one of a table.
- `json`, `all-errors`: the cases of a seed don't depend any more on the order in which the system lists a folder. The names
  are sorted, as macOS lists them.
- `build`: a constructor has to refuse what is no value. In the old mode it was enough that every writer did so later. And `na`
  is believed only of the bindings whose strings are texts.
- `strings`: the old mode asks no Lean, and compares only whether a text without half a character is accepted. Here its error's
  code and place count, and for JSON with half a character the code too. TypeScript's hash is asked for; the old mode takes the
  canonical form's outcome for it.
- `imports`: the Effect package reads the files itself; the old mode gives it what TypeScript read. In a tree with several mistakes the
  old mode lets any code pass without a word.
- `schema`, `json`: an error without a code, such as "the schema file is rejected", agreed with any error of Lean's; and in
  JSON with several mistakes any other place did, also one that isn't there.

## What is plain and what is Effect

**Plain functions** (`src/core`, `src/modes`): making cases, reading lines, judging, counting, shrinking. They run for
each case, and a random number costs 7 ns plain and 133 ns through Effect. They take data and give data, with Effect's
data modules (`Array`, `Option`, `Match`, …).

**Effect** (`src/run`): all that touches the world, once for each batch. Scopes kill processes and give the folder back,
also on Ctrl-C; a semaphore says how many runners run at once; errors are in the types. `process.ts` is the only file
with Effect's process module, which is marked unstable, and `processes.ts` the only one that asks Node about a process
that isn't ours.

Every tagged type is taken apart with an exhaustive match, so a new kind of answer, failure or finding doesn't compile
until each place handles it. The linter (`effect-tsgo`) has nearly all its rules as errors in
[`tsconfig.json`](tsconfig.json). Off are `missingPipeableSignature` and `apiStabilityLeak`, which are for published
libraries, and, in the old fuzzer's files that are used here, three rules for native methods, one for conditions and one for
JSON; in those of them that measure (`tsconfig.json` names them) and `rule-ref.ts` also those against Node's own ways.

## A new mode

1. Write a `Mode` in `src/modes`: `random` and `listed` cases, `show`, `kind` (what the report counts a case under),
   `again` (how to see it again by itself), `smaller` (what to try when shrinking; `cuts` does it for lists), and `laws`
   and `follow`, or `NO_MORE` for neither.
2. Write its runners beside it, as in [`src/modes/time-runners.ts`](src/modes/time-runners.ts): `Asks` says how the cases
   are written, with which arguments the program is called, and how a line is read. List all files each needs.
3. Add a subcommand to [`src/main.ts`](src/main.ts).
4. Test that a seed gives the old mode's cases, by a hash ([`test/cases.test.ts`](test/cases.test.ts)).
5. Add it to [`../src/broken-table.ts`](../src/broken-table.ts): every fault the old mode catches must be caught, and
   the unbroken run must be clean.

## Does it work?

`node fuzz/src/broken-table.ts --modes time,next-time` (and `next-parser`, `next-parser-lean`, …) spoils a runner in some twenty ways and shows what the old and the
new mode catch. [`test/run.test.ts`](test/run.test.ts) does the same without any built runner, with the shell scripts of
[`test/fakes.ts`](test/fakes.ts).
