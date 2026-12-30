# The fuzzer

Generated inputs go through every implementation of haus: Lean's reference (`spec/lean`), Rust, TypeScript and its Effect
package, Python, Go, Swift, the JVM, Zig, OCaml, Roc and Blood. Lean judges: what it accepts, its result, and an error's
code and place must be the same everywhere. A difference is a bug in at least one of them, or a gap in the spec.

It is a development tool of this repository, built with [Effect](https://effect.website), and never shipped.

| Mode | The question |
|---|---|
| `time` | does a text fit a std/time type? |
| `parser` | the values of a text, or its error's code and place |
| `streams` | the same for the stream readers, which get the text in pieces |
| `canonical` | the canonical form of each value (spec §12) |
| `format` | the formatters and value writers in every layout (spec §11) |
| `schema` | values decoded with a type and encoded again (spec §15) |
| `json` | the JSON forms, written and read, with a schema and without; JSON Lines (spec §16) |
| `all-errors` | every error and hint of a value or a stream, and the first alone (spec §14) |
| `schema-files` | does a random schema file load, or with which code is it refused (spec §14)? |
| `schema-lists` | the same for every small schema file that the grammar allows, and with one mistake |
| `rules` | values of the official schemas: accepted, or which rule rejects them, where, with what message |
| `rule-files` | random files of rules, and what they say to their values |
| `rule-lists` | the same for every small pattern, condition and definition, every operator with every edge number, every limit |
| `hostile` | files of rules that are made to cost much, a batch of each of 25 categories in turn |
| `build` | values built with a binding's constructors, and written (spec §11); and what only a program can do to values |
| `imports` | schema files that import each other, and packages, on disk (spec §13.3) |
| `strings` | text as the language's own string, also with half a character (spec §4) |
| `limits` | each limit of spec §7, with limits of a case's own |
| `big-limits` | texts around 16 Mi characters, one at a time (`--count 14` is all) |
| `timing`, `scaling`, `flat`, `worst` | does the cost grow no faster than the input? ([Cost](#cost)) |

`parser`, `streams`, `limits`, `schema-lists`, `rule-lists`, `schema`, `json`, `all-errors`, `build`, `imports` and `strings`
begin with a complete list (`--no-list` leaves it out). Random cases follow, `--count` of them.

```sh
sh fuzz/build.sh                                          # build the runners under test
sh fuzz/build.sh lean rust                                # or only some (its parts are named in the script)
node fuzz/src/main.ts time --count 200000                 # a new seed, printed in the first line
node fuzz/src/main.ts parser --seed 7 --runners rust,go   # Lean always judges
node fuzz/src/main.ts streams --root ../other-checkout    # the runners of another checkout (or HAUS_FUZZ_ROOT)
node fuzz/src/main.ts json --help                         # all flags of a mode
pnpm --dir typescript --filter haus-fuzz test             # its own tests; also: typecheck, lint
```

It needs a Node that runs TypeScript directly (23.6 or later), Lean (elan) and the toolchains of the languages to test. Run
its scripts through the workspace as above: `pnpm install` inside `fuzz` would make an install of its own.

CI ([`ci.yml`](../.github/workflows/ci.yml)) runs every mode on every pull request with the same seed each time, so that a
pull request only turns red for what it changes, and much longer every night with a new seed. A failure prints the seed and
keeps the findings as an artifact.

## When it finds something

Decide what the spec says, and fix the binding (or the spec). Add the shrunk input to [`../test-suite`](../test-suite), so
that it stays fixed, and the bug to [`bugs.haus`](../test-suite/bugs.haus) ([how](../test-suite/README.md#bugs)).

## Where things are

| Folder | |
|---|---|
| [`src/run`](src/run), [`src/core`](src/core) | what every mode shares: running programs, judging answers, the report |
| [`src/modes`](src/modes), [`src/values`](src/values), [`src/api`](src/api), [`src/cost`](src/cost) | the modes |
| [`src/grammar`](src/grammar), [`src/coverage`](src/coverage) | the complete lists from the grammar, and what they must reach |
| [`src/plain`](src/plain) | generators of random cases, lists of edge values, and the judges of cost: plain TypeScript, without Effect |
| [`src/typescript`](src/typescript) | the TypeScript binding's runners, called as the other bindings' are |
| [`src/broken`](src/broken) | runners broken on purpose ([Does it work?](#does-it-work)) |
| [`go`](go), [`jvm`](jvm), [`swift-runner`](swift-runner), [`schema-rust`](schema-rust), [`roc`](roc) | the other bindings' runners; more are in the bindings' own folders ([The runners](#the-runners)) |
| [`schema`](schema), [`json`](json), [`rules`](rules) | schema files for what the suites leave out |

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
and nothing else does, but for `strings`, which looks at the place of half a character.

For a stream Lean is asked twice: for the whole text, and as a stream reader. Its two answers must fit each other. They
may differ only when a byte isn't UTF-8: a stream reader comes to the errors of earlier items first (spec §6, "In
order"). There its answer as a stream reader is the right one.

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

Random files of rules are also judged by a second, partial reference ([`src/plain/rule-ref.ts`](src/plain/rule-ref.ts)), as a law for Lean.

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

## Who judges values, JSON and every error

In [`src/values`](src/values). A batch of `json` has the five kinds of [JSON](#json), and then JSON Lines, `--count` of each.

**The complete lists.** Every small type that the grammar allows and that loads (190, of up to 5 tokens) with every small
value (158): decoded, encoded, checked and written as JSON. Each of these types also reads all JSON that is written for any
of them. Then the examples of `spec/errors.haus`, which must have their codes; values without a JSON form, also in a
`Secret`; all ways to nest at the depth limit; and 150,000 short JSON texts. `json --quick`, for pull requests, leaves the
texts of three pieces out: the first line of the run says that it has a part of the list, and its last line which.
The generated code of Rust and Roc, and Python's runner, know the checkout's schema files only and sit the small types out.

**The coverage table** ([`src/coverage`](src/coverage)): a run with the lists must reach each code of decoding (`schema`,
`all-errors`) or JSON (`json`) that a text can have.

**Who judges.** Lean:

- `schema`: Lean decodes twice, with the types that our script reads from a schema file with the TypeScript binding, and with those that it reads itself (`haus-rulelang`). They must agree on whether the value fits.
- `all-errors`: errors must be there exactly when Lean has one, and Lean's must be in
  the list. For a stream, Lean reads the items as an array.

What Lean has no word on is **counted apart**, by reason and runner, and never as agreement with Lean:

| | Who says that it is right |
|---|---|
| `schema`, JSON written: another of the value's mistakes than Lean's | TypeScript's check of all errors, else it is wrong |
| `all-errors`: the errors besides Lean's, and the hints | TypeScript's check |
| JSON read with a schema: another error than Lean's `unexpected-member` | Lean, asked again without that member |
| **a gap:** JSON read, another error at another place than Lean's | nobody. Checked is only that the JSON has such a place, or that the text is no JSON at all |

**Secrets.** No message may show a part of a `Secret` (`schema`): a part of it (5 characters or more), unless the message
still has it when the case is run again with that part disguised. Then it is a word of the binding's own. A message is never
printed.

## Who judges built values, files and host strings

In [`src/api`](src/api): what a binding takes that is no text.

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
| a value with half a character; a number's text that is no token (`" 1"`, `NaN`) | spec §11: each has a mistake, and `facts` ([`src/plain/build-gen.ts`](src/plain/build-gen.ts)) says which |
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
memory can't be read the run stops.

## Does it work?

A fuzzer that finds nothing may be looking at nothing. So [`src/broken/table.ts`](src/broken/table.ts) runs every mode with
one runner broken on purpose, a binding's or Lean's, in each of the ways of [`src/broken/answers.ts`](src/broken/answers.ts):
a wrong value, code or place, a line lost, twice or in the wrong order, a crash, a hang, and so on. For the modes of cost
they are those of [`src/broken/costs.ts`](src/broken/costs.ts): time or memory by the square of the input, a crash or a hang
when it is large. Each must be caught, and the same runner unbroken must give no finding. It prints a table, and fails for a
fault that is missed and not listed in `OPEN` with its reason. CI runs it (`broken-1` to `broken-16`).

```sh
node fuzz/src/broken/table.ts --modes json,json-lean --faults wrong-place
node fuzz/src/broken/table.ts --modes timing,scaling,flat,worst --jobs 1     # they measure: one at a time
HAUS_FUZZ_BROKEN="wrong-place go-runner" node fuzz/src/main.ts parser        # by hand: the runner whose command has go-runner in it
```

[`test/run.test.ts`](test/run.test.ts) does the same without any built runner, with the shell scripts of
[`test/fakes.ts`](test/fakes.ts).

## A new mode

1. Write a `Mode` in `src/modes`: `random` and `listed` cases, `show`, `kind` (what the report counts a case under),
   `again` (how to see it again by itself), `smaller` (what to try when shrinking; `cuts` does it for lists), and `laws`
   and `follow`, or `NO_MORE` for neither.
2. Write its runners beside it, as in [`src/modes/time-runners.ts`](src/modes/time-runners.ts): `Asks` says how the cases
   are written, with which arguments the program is called, and how a line is read. List all files each needs.
3. Add a subcommand to [`src/main.ts`](src/main.ts).
4. Test that a seed always gives the same cases, by a hash ([`test/cases.test.ts`](test/cases.test.ts)).
5. Add it to [`src/broken/table.ts`](src/broken/table.ts) and to CI: every fault must be caught, and the unbroken run must
   be clean.

## What is plain and what is Effect

**Plain functions** (`src/core`, `src/modes`, `src/plain`): making cases, reading lines, judging, counting, shrinking. They run for
each case, and a random number costs 7 ns plain and 133 ns through Effect. They take data and give data, with Effect's
data modules (`Array`, `Option`, `Match`, …).

**Effect** (`src/run`): all that touches the world, once for each batch. Scopes kill processes and give the folder back,
also on Ctrl-C; a semaphore says how many runners run at once; errors are in the types. `process.ts` is the only file
with Effect's process module, which is marked unstable, and `processes.ts` the only one that asks Node about a process
that isn't ours.

Every tagged type is taken apart with an exhaustive match, so a new kind of answer, failure or finding doesn't compile
until each place handles it. The linter (`effect-tsgo`) has nearly all its rules as errors in
[`tsconfig.json`](tsconfig.json). Off are `missingPipeableSignature` and `apiStabilityLeak`, which are for published
libraries, and in
`src/plain`, `src/typescript` and `src/broken` some for native methods, conditions and JSON; where those files measure or are
programs of their own (`tsconfig.json` names them) also those against Node's own ways.

## Cost

The spec says that work and memory grow in proportion to the input (§7). No other runner's answer shows that, so these
modes, in [`src/cost`](src/cost), have steps of their own: **measurement → judgement of growth → report**.

```sh
node fuzz/src/main.ts timing --quick                                  # hostile documents that grow, through every runner
node fuzz/src/main.ts scaling --strict --runners blood                # the scaling matrix; red also for a known failure that is gone
node fuzz/src/main.ts scaling --quick --cells generic/dead            # only the cells whose names start so
node fuzz/src/main.ts flat --quick                                    # 256 MB through every stream reader
node fuzz/src/main.ts worst                                           # time for a step and memory for a character of the dearest inputs
```

The judges (`judging` in [`src/plain/measure.ts`](src/plain/measure.ts), `judgingFlat`, `measuring`) run nothing: they ask
for one measurement after the other. So [`test/cost.test.ts`](test/cost.test.ts) tests them with recorded numbers. One
program runs at a time.

| Step | Where |
|---|---|
| Measurement: CPU time, peak memory, limits on both; killed when interrupted | [`src/cost/measuring.ts`](src/cost/measuring.ts) |
| Judgement: fine, too little work to judge, unconfirmed, bad | [`src/cost/judgement.ts`](src/cost/judgement.ts) |
| Report, and what makes it red | [`src/cost/report.ts`](src/cost/report.ts); all together in [`cost.ts`](src/cost/cost.ts) |

**What makes a run red**, besides growth:

- A run without an answer: a crash, a hang, a limit that was reached, also when a step is measured again.
- A runner that isn't built stops the run. One without a measured cell, or without a single one that had enough work to judge, makes it red. So a run of a few small cells of a fast runner is red: take larger ones.
- `flat`: a reader too slow for the longest stream.
- `worst`: a wrong answer and a missing one. The numbers themselves aren't judged, as nobody has said yet how much is too much.
- After 20 new bad cells of a runner the rest of them isn't measured, and the run says how many are missing.

**What it can't see:** work that is quadratic but cheap. Copying memory is some 50 GB a second, so a name of 128,000
characters copied twice for each of 8,000 instances adds only 40 ms: the ratio stays under the threshold. And with
`--quick` most cells of the fast runners have too little work to judge: the last line of the report counts them.

### Timing

`timing` checks spec §7 "Work" (rule `limits.work.proportional`): parsing and the canonical form take time O(*n* log *n*) in
their input, whatever the input, and memory linear in it. It runs each binding's runner (parse, `--canonical`, `--stream`)
on families of hostile documents that grow step by step ([`src/plain/families.ts`](src/plain/families.ts)).

| Families | |
|---|---|
| Keys | many keys in one record (`keys-many`); keys that collide under `h = 31·h + c`, Java's `String.hashCode` (`keys-collide`), and in MurmurHash3 whatever its seed, OCaml's `Hashtbl.hash` among others (`keys-murmur`: 8-byte segments in two spellings with one hash, 2^20 keys); keys sharing a 200-character prefix; a duplicate key after all of them (`dup-late`, `dup-late-murmur`); one key or tag of *n* characters |
| Numbers | many literals at the limits (829 hex digits, 1000 digits, exponents ±6144), and, with the bytes fixed, literals whose length or exponent doubles up to the limit (`hex-length`, `decimal-length`, `fraction-length`, `exponent-size`): the work per byte must stay flat |
| Strings | one long string, of escapes only, of 2- to 4-byte characters; a block string of many lines; a long byte string |
| Shape | wide arrays and payloads, many lines, many top-level values, many comments, block comments nested *n* deep (they have no depth limit); an error at the end of a long line or of many lines (its place is counted); values nested 256 deep, doubling the depth with the bytes fixed (`depth`), and one level past the limit around *n* bytes (`deep-past`: rejected at once) |

**Measuring.** A run's time is its CPU time, or the time by the clock if that
is less (a garbage collector on several threads). So other programs on the
machine change it little. A small `python3` wrapper asks the system for it
(`wait4`), and for the peak memory; without `/usr/bin/python3` it is the time by
the clock. Each call pays the start of its process (a JVM, Python,
Node), which would flatten the ratios at small sizes. So a tiny document
(`0`) is timed three times first, the runner's baseline, and its fastest
time is subtracted from every run: what is left is the work. A later run that
is faster lowers the baseline. A step whose
work is near or above the floor is timed three times and the fastest
counts (noise only adds time); while the work is tiny, one run, and the
sizes grow fourfold.

**Judging.** The ratio of a step is how its work grew against the step
before, scaled to a doubling of the input: 2 is linear, about 2.1–2.2 is
*n* log *n* at these sizes, 4 is quadratic. For the families that keep the
bytes fixed it is the growth of the work per byte as the parameter doubles,
on the same scale (flat is 2). A ratio counts (is *judged*) only when both
steps did at least 25 ms of work: below that, start-up noise,
JITs and caches decide it. A family fails when two judged steps in a row
have a ratio above 3: one high ratio is often a garbage collection, two in a
row are not, and a quadratic binding gives 4 at every step. A suspected
failure is timed again (three runs of the last three steps) before it
counts. A step that runs out of time where the step before predicted far
less fails too; a family stops growing at its first failure or crash, and
before a step that would take about half the time limit.

**Memory.** Each run's peak is recorded as the system counts it, and the baseline document's peak is subtracted. It is judged
as time is: its ratio per doubling of the input, where both steps took at least 32 MB. Below that, allocator and heap sizing
decide.

**Safety.** One runner call at a time, never in parallel. Each call has a time limit (of CPU time; 5 times it by the clock)
and a memory watchdog: the memory of the runner's process tree is read every 25 ms, and the tree is killed above the limit
(1500 MB for `timing`): macOS caps no process's memory, and swapping hurts the machine. Without a way to read memory the run
stops. Documents go to a temporary folder.

`--quick` (CI) has sizes from 256K to 4M, half a megabyte where the bytes are fixed, every other parameter, and one run for
each step. A family stops after two judged steps that pass, so a slow binding never gets to 4M.

### Flat memory

`flat` is in [`src/plain/flat.ts`](src/plain/flat.ts). Spec §7: a stream reader holds at most the
longest value (`maxValueLength`), one chunk and a bounded amount per
nesting level, never the values it has given. A proof of the reader's
design can't see a binding that keeps the values it read or never shrinks
its buffer, so this streams small values (about 50 bytes each, of every
kind: records, strings with escapes, block strings, byte strings, numbers,
variants, comments) through each runner's `--stream-stdin` mode (the
protocol above): made piece by piece as the runner reads them, through a
pipe, never written to disk. Three streams per runner: 16M (a warm-up:
garbage-collected heaps grow to their working size; the JVM gets one of 128 MB,
as its own choice grew from 300 to 690 MB, and up to 256M), 64M (the reference) and 1G (256M with
`--quick`), each checked for the right number of values. A runner
fails when its peak RSS at the largest stream is more than 32 MB
above the reference's, twice: a reader that keeps its values or its
input grows by at least the bytes between the two (960 MB; 192 MB with
`--quick`), and one that leaks a few bytes per value by tens of MB, while
the readers that keep nothing stay within a few MB. A kill by the
memory watchdog is a failure here.

Two more streams are one value that never ends and isn't UTF-8: a run of
continuation bytes (0x80), outside a string (`continuation`) and inside one
(`continuation-in-string`). A reader must reject them, with any code, and its
memory must stay as flat. A reader that counts characters towards the value
limit counts none here, so it keeps the whole stream. The readers that fail
today are in [`src/plain/known.ts`](src/plain/known.ts), as `flat/…`
([Known failures](#known-failures)). Lean has no stream reader, and sits it out.

### The scaling matrix

`scaling` does the same for schemas and rules: it runs generated
hostile inputs at growing sizes and fails when the time or the memory grows
faster than the input. The cells are in [`src/plain/scaling.ts`](src/plain/scaling.ts).

**A cell** is `construct/shape/operation`, sometimes with a variant at the
end.

| Part | Values |
|---|---|
| Construct: what refers to something | alias, spread, generic application, import, function call, named pattern, `chars` reference, nested binder, field, attribute, `is` condition, condition clause; and two that are only data, literal and comment |
| Shape: how the references lie | `chain` (each to the one before), `fan` (many to one), `diamond` (each twice to the one before: 2^n paths), `wide` (one definition with many parts), `deep` (one definition nested deep), `dead` (something large that has no effect: unused definitions, parameters and imports, `p*0`, spreads of nothing) |
| Operation | `schema-load`, `rule-load`, `decode`, `check` (a rule), `all-errors`, `json`, `format`, `hash`; and two functions of TypeScript, `plain` and `declarations` |

**The input** is everything the binding reads: the schema and the data. A
cell that decodes doubles both. So work of schema size × data size counts as
quadratic, although it is linear in the data for any one schema.

**Judging** is that of [Timing](#timing), with these differences:

- The threshold for two steps in a row is a ratio of 2.8, halfway between linear (2) and quadratic (4).
- When only the last ratio is high, a size in between is measured to decide.
- A kill, for time or for memory (3 GB), is a failure. So is an answer the cell doesn't expect.
- A cell marked `refusable` may end in a clean limit error, one of `LIMITS`.
  Then the growth before the first refusal is forgiven, because the limit
  bounds it. What the refusals cost is still judged, so a limit that is
  checked after the work fails.
- A cell with a `cost` is judged against that instead of the input's size: where
  the load cost pays for more than the text, such as P² for the P positions of a
  pattern, or the members that spreads copy.
- `step-budget` is never a limit. It is a binding's own mistake (spec §14, §15),
  so a cell that ends in it fails, and so does a case of the other modes, also
  when every runner says it ([`src/plain/step-budget.ts`](src/plain/step-budget.ts)).
- The JVM gets a heap of 2 GB (`-Xmx2g`), and its memory is judged only from
  1 GB: its heap grows a good while before it is collected.

- A cell with a `stackKb` gives the program's main thread a stack of that size
  (`ulimit -s`). TypeScript, Go and the JVM sit it out: their runtimes give a
  thread a stack of its own.

**Runners.** A cell uses the modes of the runners below: `--schema-check`,
`--imports`, the batch format of the rule runners (also for `decode`: a value
of any schema), `--all-errors`, `--json`, `--format` and `--build`. A binding
whose runner has no mode for a cell sits it out, and the end of the output says
why (`BINDING_TOOLS` in [`src/plain/matrix-tools.ts`](src/plain/matrix-tools.ts)).

#### Known failures

[`src/plain/known.ts`](src/plain/known.ts) lists the cells that fail today: the bindings,
the cells and the finding. A run fails only on a failure that isn't in it.
A cell in the list that passes is printed as "no longer bad". Take it out then. With
`--strict`, as in the nightly run, it fails the run, so the list can only get
shorter. An entry marked `fullOnly` needs the sizes of the full form to fail. One
marked `unsteady` is so near the threshold that some runs pass it; it is never
reported. `until` names a commit that should fix the entry: when it is merged, run
the cells and take the entry out.

Before you add an entry, run the cell alone, twice, on a quiet machine.

#### Adding a row

1. Add the construct to `CONSTRUCTS` in [`src/plain/scaling.ts`](src/plain/scaling.ts).
2. Add its cells to `CELLS`: a generator that takes a size, and three sizes
   (the first, the last with `--quick`, the last without). Start small enough
   that a quadratic binding gets three steps between 25 ms and a few seconds.
3. Mark a cell `refusable` only if a limit of the spec may stop it.
4. Run the fuzzer's own tests. [`test/plain/scaling.test.ts`](test/plain/scaling.test.ts) names every shape and
   operation that has neither a cell nor a reason in `LEFT_OUT`, and checks that
   the schemas load.
5. Run the cells on every binding: `scaling --cells NAME`.

## The runners

| Parser | Runner |
|---|---|
| Lean | `haus-ref --batch DIR N` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| Rust | [`rust/haus/examples/fuzz_runner.rs`](../rust/haus/examples/fuzz_runner.rs) |
| Roc | [`roc/fuzz/runner.roc`](../roc/fuzz/runner.roc) |
| TypeScript | [`src/typescript/ts-runner.ts`](src/typescript/ts-runner.ts) |
| Python | [`python/fuzz/runner.py`](../python/fuzz/runner.py) |
| Go | [`go/`](go) (`go-runner`) |
| Swift | [`swift-runner/`](swift-runner): a package of its own on [`../swift`](../swift) (a directory named `swift` would clash with it: SwiftPM names packages by their directory) |
| JVM | [`jvm/`](jvm) (`jvm-runner`) |
| Zig | [`zig/test/fuzz_runner.zig`](../zig/test/fuzz_runner.zig) (`zig-runner`, built by `zig build fuzz-runner`) |
| OCaml | [`ocaml/fuzz/runner.ml`](../ocaml/fuzz/runner.ml) (`ocaml/_build/default/fuzz/runner.exe`, built by dune): a clean-room test implementation of the spec, with `--stream`, `--canonical`, and `--format STYLE` / `--write STYLE` (`--indent N --width N`) in the formatter protocol below; also `--schema` and `--schema-check` (below) |
| Blood | [`blood/fuzz/`](../blood/fuzz) (`fuzz/.build/blood-runner`, built by `sh fuzz/build.sh blood`): every mode of the runners but `--time`, `--imports` and `--strings` |
| Stream readers | the same runners with `--stream` |

A new binding needs a program that reads `DIR/00000.haus` … `DIR/{N-1}.haus`
and prints those lines (with `--stream`: through its stream reader, chunk k
of case i being `[1, 2, 3, 5, 8, 13, 64][(i + k) % 7]` bytes), plus an entry
in [`src/modes/text-runners.ts`](src/modes/text-runners.ts) and, for the modes of cost,
[`src/plain/timing-runners.ts`](src/plain/timing-runners.ts); `flat` also needs `--stream-stdin` (below).

### The line formats

A runner is called `program [MODE …] DIR N` and prints
exactly one line per case, in order, and nothing else on standard output:

| Mode | A case that is accepted | A case that is rejected |
|---|---|---|
| (none), `--stream` | `ok ` and a JSON array with one element per top-level value, each in the suite's JSON encoding of `test-suite/README.md` but with its keys written without `_`: `{"num": "19.90"}`, `{"bytes": "0b34"}`, `{"rec": {…}}`, `{"tag": "Some", "args": […]}` (`{"tag": "None"}` without arguments) | `err LINE COLUMN CODE REASON` |
| `--stream-stdin` (no `DIR N`) | one stream read from standard input through the binding's stream reader as a program would read it (Rust `haus::stream::values`, TypeScript `parseStream`, Python `parse_stream`, Go `NewStreamReader`, the JVM's `StreamReader` on `System.in`; Swift, Zig and OCaml push 64 KiB reads, Zig's values in an arena reset after each; Roc pushes `Stdin.bytes!` chunks), each value dropped once read: `ok COUNT`, the number of values (the mode `flat`) | `err LINE COLUMN CODE REASON` |
| `--canonical` | `ok ` and a JSON array of strings, the canonical form (spec §12) of each top-level value | `err LINE COLUMN CODE REASON` |
| `--format STYLE --indent N --width N [--stream]` | `ok ` and the formatted text as a JSON string; with `--stream`, formatted as a stream (spec §11: a comma after a single item too) | `err LINE COLUMN CODE REASON` |
| `--write STYLE --indent N --width N [--stream]` | `ok ` and a JSON object: `"values"`, the array of each value written alone, and `"file"` (the whole file; with `--stream`, written as a stream, a comma after a single value too) or `"stream"` (a writer that always writes a stream: every value with a comma, `--stream` or not), or `null` where the binding has no such writer | `err LINE COLUMN CODE REASON` (an encoding error `0 0`: a writer's error has a path, not a place, and paths aren't compared) |

`LINE` and `COLUMN` are the error's place (spec §8), 1-based; `0 0` where
the binding gives none, as for `invalid-utf8`, whose place is informative
(spec §8) and never compared. `CODE` is the code of spec §17, and `REASON`
the rest of the line, free text. JSON key order and whitespace don't
matter: lines are compared as parsed JSON.

`--stream` with `--format` or `--write` is the stream option of spec §11; it
comes after the mode's other arguments, before `DIR N` (a runner may take it
anywhere before them; `--stream` alone is still the stream reader). It
changes only the file: `"values"` are each value alone, never followed by a
comma, and the key stays `"file"`.

### std/time

`time` sends generated strings through the Lean model ([`spec/lean/Haus/Time`](../spec/lean/Haus/Time), proven to compute the
rules of [`std/time.md`](../spec/std/time.md)) and every checker. A runner reads lines `TYPE HEX`, the text as hex of its
UTF-8, and prints `ok` or `no`. [`src/plain/time-gen.ts`](src/plain/time-gen.ts) builds strings for each type from their parts,
weighted towards the edges: leap and century years, day 29–32, `24:00:00`
and `:60`, fractions of 0, 9 and 10 digits, `-00:00` and `+24:00`, zones
with `.`, `..` and empty parts or 255–256 characters, durations at the 2³²
and 2⁵³ bounds and with hundreds of digits, zero components among ones that
aren't, and zero seconds alone (`PT0S`, `PT0.000S`). Some are given to the wrong
type, and 40% are then mutated (characters removed, inserted or replaced
with separators, `NUL`, non-ASCII).

| Checker | Runner (`FILE` of lines `TYPE HEX`, the text as hex UTF-8; prints `ok` or `no`) |
|---|---|
| Lean | `haus-ref --time-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| Rust | [`rust/haus/examples/time_runner.rs`](../rust/haus/examples/time_runner.rs) |
| Roc | [`roc/fuzz/time_runner.roc`](../roc/fuzz/time_runner.roc) |
| TypeScript | [`src/modes/time-typescript.ts`](src/modes/time-typescript.ts) |
| Python | [`python/fuzz/time_runner.py`](../python/fuzz/time_runner.py) |
| Go | [`go-runner --time`](go/time.go): `schema.CheckTime` |
| Swift | [`swift-runner --time`](swift-runner/Sources/swift-runner/Lines.swift): `checkTime` |
| JVM | [`jvm-runner --time`](jvm/src/main/java/org/hausfmt/fuzz/TimeMode.java): `StdTime.check` |
| Zig | [`zig-runner --time`](../zig/test/fuzz_schema.zig): `time.check` |

### Rules

`rules` is about the rules of the official schemas (spec/packages.md §6,
spec/rules.md): `Money` and `Currency` of `@haus-fmt/money`, `LatLng` and
`BBox` of `@haus-fmt/geo`, `Url`, `Email`, `Ipv4`, `Ipv6` and `Ip` of
`@haus-fmt/net`, and `Uuid` of `std/uuid`, their rules in the rule
language in their schemas. Generated values and near misses of each type are
decoded as whole values (test-suite/rules/formats.md, Appendix A, `=TYPE HEX`) with the suite's
copies of the schemas (`test-suite/rules/schemas/`, byte for byte the live
files) by every rule-language runner of the batch format
([`src/modes/rule-runners.ts`](src/modes/rule-runners.ts)):
`lean`, `rust`, `python`, `go`, `zig`, `swift` (`fuzz/.build/swift-rule-runner`),
`roc` (`roc/scripts/rule-runner.sh`), `jvm` (`jvm/scripts/rule-runner.sh`, from
the class directories `fuzz/build.sh jvm` builds), `ocaml`
(`ocaml/_build/default/fuzz/rule_runner.exe`) and `blood`
(`fuzz/.build/blood-runner --rules`), and TypeScript ([`src/typescript/rule-runner.ts`](src/typescript/rule-runner.ts)).

[`src/plain/rules-gen.ts`](src/plain/rules-gen.ts) generates, for `Money` and `Currency`:
currency tags of 1–6 characters, mostly 2–4 capitals, some with lowercase
letters, digits, `_` or characters that can't be in a tag, and with payloads
(`EUR(1)`, `EUR {}`, `EUR([])`); amounts in every spelling of a `Decimal`
(scales, exponents, `-0.00`, hex and binary, `_`, at the length and exponent
limits) and things that aren't one (`NaN`, strings, tags). For `LatLng` and
`BBox`: coordinates at ±90 and ±180 and one float either side, exactly
halfway to the next float beyond a bound (ties to even: onto the bound) and
a hair either side, literals that round onto a bound
(`90.00000000000000001`) or just below it (`89.999…9`), `-0` and `0` in every
spelling, `NaN` and the infinities, overflow, underflow to zero and
subnormals, integers and floats, hex and binary, hundreds of digits; boxes
with the latitudes in and out of order, equal, `-0` against `0` and one float
apart, across the antimeridian and at ±180. For `Uuid`: texts of any version
and variant, the nil and the max UUID, and near misses of them (uppercase
digits, one or all; a character that is no lowercase digit, non-ASCII digits
and hyphens among them; hyphens moved, missing or replaced; one character
more or less; braces, `urn:uuid:`, space around), some characters written as
escapes. For `@haus-fmt/net`'s types: URIs of several schemes with an
authority (a name, an IPv4 address, an IPv6 or IPvFuture literal in brackets,
userinfo, a port), a path, a query and a fragment, percent-encodings good and
bad; dot-atom addresses with labels at and over 63 characters and domains at
the lengths of RFC 5321; IPv4 octets with leading zeros and out of range;
IPv6 texts of up to ten groups with `::` none, once or twice, IPv4 tails and
zone ids; each also as a near miss (a character removed, doubled or replaced
by one a URL, an address or an IP never takes) or as another type's text,
some characters written as escapes. Near misses: the wrong number of
arguments), record payloads, other tags, other kinds of values, the other type
of the schema; a few are mutated as text.

Compared, line by line, with Lean's model: the verdict of the batch format, `ok`, `no HEX` (the type's own
rule), `at PATH HEX` (a part's rule, at its place) or `err CODE` (the schema
or the syntax), the rule's message included.

A fifth schema isn't an official one:
[`rules/costly.schema.haus`](rules/costly.schema.haus) has rules that take
almost as many operations and steps as the limits allow, on values of a few
characters, and compares long texts of the schema. All of it is within the
step budget (spec/rules.md §7), so a `step-budget` there is a binding's
mistake: OCaml, Blood and Roc had one each.

#### Rules files

`rule-files` fuzzes the rule language itself: generated rules files and test strings
([`src/plain/rule-gen.ts`](src/plain/rule-gen.ts)) through the same runners, comparing each file's load verdict (with its
error code) and every case's verdict and message. A share of the files (2%) are worst cases
([`src/plain/rule-hostile.ts`](src/plain/rule-hostile.ts)), and `hostile` has only those, one category a batch.

A part of the list of `rule-lists` is [`src/plain/rule-list.ts`](src/plain/rule-list.ts): every operator, comparison, range
and set on the integers around 0, 2^31, 2^53, 2^62 and 2^63, as captures, defaults, literals, lengths and arguments; every
type a rule can take at its ends; long texts as defaults. Its results are worked out with BigInt, not taken from an engine,
so Lean is checked too.

The worst-case categories: function chains that double or triple (`fn-cond`,
`fn-range`, `fn-named`, `fn-tag`, `fn-unused`, `fn-kinds`), patterns at the
position limits (`pat-1024`, `pat-256`), nesting at 128 and deep text
(`nest-128`, `deep-text`), long chains of operators and items (`op-chain`),
64 examples (`examples-64`) and thousands of definitions (`many-defs`); and
security round 2's, most of them near and past the load cost budget of a
schema (2^24, a use costing `32 × N + P × (P + R)`, spec/rules.md §7.3; a file
near the budget starts with a comment giving its cost):

| Category | What | Size |
|---|---|---|
| `budget-uses` | one pattern of about 1024 positions (1024 alternatives under a star, 1024 literal characters, wide sets before distinct characters, two such universes, a star and a long tail) used one fewer than the most the budget allows, the most, one or two more, and 100 times: by name, written out for each use, all in one clause, in tag clauses | ≤ 130 KB |
| `budget-nodes` | uses that cost by their nodes: `(""*255)*255 ""*253` 255–1000 times, 1024 characters before or after 1000–62,000 `""`, stars nested 64–129 deep around 256 or 1024 alternatives | ≤ 230 KB |
| `wide-sets` | sets of 1000–10,000 items against texts of up to 15,000 of their characters, unions, patterns of such sets just under and past the budget alone, 1024 crossed sets of 13–15 runs (15: over by the nodes alone), hundreds of copies of a 10,000-item set | ≤ 300 KB |
| `ambig-grid` | the ambiguity check's worst families: grid(k) up to k = 202 (0.97 of the budget at 200), with a capture, ambiguous two levels down; tries(l, k); 512 nested ranges and 512 sets of 27–29 runs | ≤ 390 KB |
| `empty-readings` | `({c1: ""} \| "") … "a"` (2^n readings, rule-invalid at once), its variants and places, and the unambiguous `({c1: "b"} \| "") …`; n up to 33 | ≤ 2 KB |
| `big-numbers` | rule numbers of 999–100,000 characters (`_` counted) in comparisons, sets (with data numbers of up to 1001 digits), counts, capture ranges, calls, examples | ≤ 110 KB |
| `messages` | `otherwise`/`by` texts of 1–20,000 characters (511–513 code points with astral characters, escapes, combining marks), with control, bidi and U+2028/9 characters escaped or raw, or allowed neighbours | ≤ 200 KB |
| `deep-chains` | chains of up to 10,000 definitions (functions, sets, named patterns plain, doubling, counted), calls nested up to 20,000 deep, captures up to 5000 | ≤ 270 KB |
| `new-limits` | binders, `chars` unions, function parameters and `is` conditions at and past their limits | ≤ 300 KB |
| `quotes` | quotes in a row (`""""` is two strings, never the start of a block string), and after them types in up to 4000 parentheses or a comment with a character that no file may hold | ≤ 10 KB |
| `dead` | what has no effect: parts of up to 4000 positions repeated no times (`p*0`, `p*0..0`), a few times or thousands of times, near and past the budget; long sums and thousands of calls for a parameter that isn't used; patterns, sets and functions that nothing uses; spreads of nothing in types with thousands of instances | ≤ 150 KB |
| `decimal-ext` | comparisons of two `Decimal`s with exponents of ±6144 and literals of 1000 characters, of one value in two spellings, and of values that differ in the last digit; also 1000 of them in one value | ≤ 2 MB of cases |

### Schema decoding

`schema` decodes with a schema (spec §15): generated values are
decoded with a type of the schema suite ([`test-suite/schema`](../test-suite/schema),
plus [`schema/fuzz.schema.haus`](schema/fuzz.schema.haus) for the integer
sizes, std/time types and nestings the suite leaves out) and encoded again,
by the Lean reference decoder and by each binding. They must agree on
accepting or rejecting, and on the canonical form (§12) of what is encoded; and
an error has a code and a place.

[`src/plain/schema-gen.ts`](src/plain/schema-gen.ts) generates a value for each type
from its resolved form (the JSON that
[`spec/lean/scripts/schema-types.ts`](../spec/lean/scripts/schema-types.ts)
writes for Lean): mostly values the type accepts, written with varied
formatting, and near misses: the wrong kind of value, missing and extra
fields, unknown tags in open and closed variants, the wrong number of
arguments, `Some` without its argument. Numbers sit on the edges: integers
at and just past each range and at the number limit (where the canonical
form switches to hex), `-0` in every spelling, floats as their exact decimal
value or exactly halfway to the next float (or a hair either side, which
catches rounding to binary64 before binary32), near overflow and underflow;
decimals with scales, exponents and negative zeros. Strings have escapes,
control and bidi characters and astral characters; keys sort differently by
code points and by UTF-16 units; `Any` gets arbitrary values; recursive
types sometimes go down to the nesting limit (256) and past it. A case that
disagrees is shrunk to the smallest value with the same pattern of
disagreement.

| Decoder | Runner (`FILE` of lines `SUITE TYPE HEX`, the value's text as hex UTF-8; prints `ok <canonical>` or `err …`) |
|---|---|
| Lean | `haus-ref --schema-batch TYPES FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| TypeScript | [`src/typescript/schemas.ts`](src/typescript/schemas.ts): `compileSchemaFile`, `h.decode`, `h.encode` |
| TypeScript (`typescript-codec`) | the same file: `h.parse` of the text and `h.stringify` (minimised) of the result on the generic path (`withCodec(…, "generic")`, compared with Lean), and on each compiled path checked against it: closures, code generated at runtime, and code generated ahead by @haus-fmt/import (each schema file built into a module with `optimize` for all its types, loaded, which marks its schemas as `h.optimize` does; needs `typescript/packages/import/dist`). On the case, on texts near it and on values near the decoded one: the same values, texts and errors, and no falling back on what the generic path accepts ([`src/typescript/codec.ts`](src/typescript/codec.ts)); a difference is a crash |
| Effect | the same file: its schema builder (`compileSchemaFile` of `dist/schema-file.js`, behind `Haus.compile`), `decodeValue`, `encodeValue` |
| Rust | [`schema-rust`](schema-rust): the code haus-fmt-build generates for each schema |
| Rust (`rust-check`) | [`schema-rust/src/check_runner.rs`](schema-rust/src/check_runner.rs): haus-fmt-schema's runtime checker, `Schema::decode` |
| Roc | [`roc/schema_runner.roc`](roc/schema_runner.roc), with the modules `haus-gen roc` generates ([`roc/gen_schemas.ts`](roc/gen_schemas.ts)) |
| Python | [`python/fuzz/schema_runner.py`](../python/fuzz/schema_runner.py): `haus.schema.compile_schema`, `decode`, `encode`; with `--compare`, each case is also decoded with the native core switched off (from the text and from the value, with the default limits, small ones and a small step budget), and a decoded value or error that differs is a crash. |
| Go | [`go-runner --schema`](go/schema.go): package schema's `Parse`, `Type.Decode`, `Type.Encode` |
| Swift | [`swift-runner --schema`](swift-runner/Sources/swift-runner/Lines.swift): `HausSchema(bytes:)`, `SchemaType.decode`, `encode` |
| JVM | [`jvm-runner --schema`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `Schema.parse`, `SchemaType.decode`, `SchemaType.encode` |
| Zig | [`zig-runner --schema`](../zig/test/fuzz_schema.zig): `schema.load`, `decoding.decode`, `decoding.encode` |
| OCaml | [`runner.exe --schema`](../ocaml/fuzz/lines.ml): `Packages.compile` of the schema text, `Decode.decode_value`, `Decode.encode` (revealing secrets) |
| Blood | [`blood-runner --schema`](../blood/fuzz/lines.blood): `compile_text_with_packages` of the schema text, `decode_value_with`, `encode_decoded` (revealing secrets) |

A SUITE with a `/` in it is a path from `test-suite/schema` to a schema file,
without `.schema.haus`. [The scaling matrix](#the-scaling-matrix) uses it for
its own schemas. The runners of Go, Rust (`rust-check`), the JVM, Swift, Zig,
OCaml and Blood take it, in `--schema`, `--all-errors` and `--json write` where they
have them.

Nothing is masked: every binding's default host types keep the value (spec
§13.4), so every runner must agree with Lean exactly. An error is
`err <place> <code> <reason>`. Lossy host types (Effect's
`BigDecimal` and `DateTime`) are opt-in codecs that the runners don't use.

### Every error

`all-errors` tests data checking in every-error mode (spec §14, "Every
error"): generated documents and streams are checked against the types of
[`test-suite/schema`](../test-suite/schema), [`schema/fuzz.schema.haus`](schema/fuzz.schema.haus),
[`test-suite/stream/typed.schema.haus`](../test-suite/stream/typed.schema.haus)
and [`test-suite/rules/schemas`](../test-suite/rules/schemas) by every
binding that implements a data checker (TypeScript, Rust, Go, Zig, OCaml and Blood;
Python, Swift, the JVM and Roc have no data checker with hints and all-errors
mode).

[`src/plain/all-errors-cases.ts`](src/plain/all-errors-cases.ts) generates a mix of valid values,
single-error and multi-error values (records with multiple missing/wrong/extra
fields, arrays and maps with multiple failing elements, positional variants
with multiple bad arguments), values hitting `Secret` (verifying one
`invalid-secret` at the secret and zero hints inside), `@deprecated` fields
and tags, `std/time`, `std/uuid` and ruled types (verifying `rule-rejected` /
`invalid-time` and that failed parts suppress the outer rule), and `Stream`
inputs with valid items, failing items, and trailing syntax or invalid-UTF-8
errors.

Each runner takes `--all-errors FILE` with lines `SUITE TYPE MODE HEX` (`MODE`
is `all` or `first`; `HEX` is raw UTF-8 bytes) and prints one JSON line per
case: `ok [{"kind":"error"|"hint"|"syntax","code":"…","place":"$.a","line":0,"column":0}, …]`.
In `all` mode, `error` and `hint` issues are compared as a **multiset** of
`(kind, code, place)` (spec §14, `schema.check.all-errors-no-order`), and
`syntax` errors by `(code, line, column)` (`invalid-utf8` by code only, spec
§8). Every runner is also checked for consistency between `all` and `first`
modes: `first` reports 0 errors iff `all` reports 0 errors, at most 1 error,
and every issue in `first` appears in `all`'s multiset.

| Checker | Runner (`--all-errors FILE`) |
|---|---|
| TypeScript | [`src/values/typescript.ts`](src/values/typescript.ts): `parseSchemaFile`, `checkText` |
| Rust | [`schema-rust/src/check_runner.rs`](schema-rust/src/check_runner.rs) `--all-errors`: `Schema::check_bytes_report` |
| Go | [`go-runner --all-errors`](go/schema.go): `Schema.CheckTextResult` |
| Zig | [`zig-runner --all-errors`](../zig/test/fuzz_schema.zig): `haus.decoding.checkReport` |
| OCaml | [`runner.exe --all-errors`](../ocaml/fuzz/lines.ml): `Decode.read_text` |
| Blood | [`blood-runner --all-errors`](../blood/fuzz/lines.blood): `check_data_text` |

### JSON

`json` is about the JSON mappings (spec §16): generated inputs go through
the Lean reference converters and every binding's, in five directions, and
must agree on accepting or rejecting and on the result, and on the error
code (spec §17) of errors at the same place.

| Mode | Input | Does | Compared |
|---|---|---|---|
| `write` | haus text and a type | decode, write schema-based JSON (§16.3) | the JSON as data: member order doesn't matter, numbers compare by their text |
| `read` | JSON text and a type | read schema-based JSON, encode | the canonical form (§12) |
| `haus-json-write` | haus text | self-describing JSON, in its envelope (§16.2) | the JSON as data |
| `haus-json-read` | JSON text | read self-describing JSON | the canonical form |
| `import` | JSON text | import JSON, without a schema (§16.1) | the canonical form |

The types are the schema fuzzer's, plus
[`test-suite/json/schema-based.schema.haus`](../test-suite/json/schema-based.schema.haus)
and [`json/names.schema.haus`](json/names.schema.haus) (a record payload with
a field named `_tag`, which has no schema-based form). A schema file a binding
rejects makes every case of it `err` for that binding.
[`src/plain/json-gen.ts`](src/plain/json-gen.ts) generates the JSON:

- `write` takes the schema fuzzer's values (above). `haus-json-write` takes
  random haus values, values of the schema types, the conformance suite's
  valid files, and nesting at the depth limit (`[`, `{ a:`, `Some(`,
  `T { a:`).
- `read` takes schema-based JSON generated from the type, and the JSON Lean writes
  for generated values (a third of the cases), then near misses: the wrong
  kind of value; missing, extra and repeated members; `_tag` missing,
  renamed, repeated, not a string, not a tag; `value` and `values` swapped
  or of the wrong length; `null` for a `Maybe` that is tagged and the tagged
  form for one that uses `null`, `null` for an optional field; unknown tags
  bare, with `_args` (empty, not an array, not self-describing values) or with other members (`args` among them, an ordinary member); base64
  without padding, with the URL alphabet, whitespace or pad bits; integer
  strings with `+`, leading zeros, exponents, separators, at the 64-bit and
  number limits; decimal strings that aren't JSON numbers; floats exactly at
  and halfway between floats, `"NaN"` and its misspellings; lone surrogates.
- `haus-json-read` takes the self-describing JSON of random values and
  mutations of it: envelopes missing, with other members, another `_haus`
  (`2`, `"1"`, `1.0`) or a member missing; bare numbers, `true`, `null`,
  `_num`s that aren't normalized or are past the number limit (and integers
  whose hex form fits), uppercase or odd hex, tags that aren't tags, empty
  `_args`, the keys without `_`, extra members, records of bare values;
  raw DEL, C1 and bidi controls; and nesting at the JSON limit (4·256 + 2).
- `import` takes any JSON (envelopes and `_tag` objects among it, which it
  reads as records): numbers at the edges (`-0`, `1E+05`,
  exponent and length limits), strings with escapes, duplicate names, and
  nesting at the limit (256), as well as text that isn't JSON.

All of it is written with varied whitespace and escapes (`\u` for any
character, surrogate pairs, `\/`), sometimes with a byte order mark, and
some of it is edited as text (characters deleted, inserted, duplicated, cut
short) or isn't UTF-8.

| Converter | Runner (`MODE FILE`; lines `SUITE TYPE HEX` for `write` and `read`, `HEX` for the others) |
|---|---|
| Lean | `haus-ref --json-batch`, `--json-read-batch`, `--haus-json-batch`, `--haus-json-read-batch`, `--import-batch` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)) |
| TypeScript | [`src/typescript/json.ts`](src/typescript/json.ts): `h.decode` and `h.toJson`, `h.fromJson` and `h.encode`, `toHausJson`, `fromHausJson`, `importJson` |
| Effect | the same file: `decodeValue` and `Haus.toJson`, `Haus.fromJson` and `encodeValue`, `Haus.toHausJson`, `Haus.fromHausJson`, `Haus.importJson` |
| Rust | [`schema-rust/src/json_runner.rs`](schema-rust/src/json_runner.rs): the `ToJson` and `FromJson` code haus-fmt-build generates, `haus::json::to_string` and `from_str`, `haus::to_haus_json`, `from_haus_json`, `import_json` |
| Roc | [`roc/json_runner.roc`](roc/json_runner.roc), with the modules `haus-gen roc --json` generates ([`roc/gen_json_schemas.ts`](roc/gen_json_schemas.ts)) and `JsonValue` |
| Python | [`python/fuzz/json_runner.py`](../python/fuzz/json_runner.py): `SchemaType.to_json` and `from_json`, `haus.to_haus_json`, `from_haus_json`, `import_json` |
| Go | [`go-runner --json MODE`](go/json.go): `Type.Decode` and `Type.ToJSON`, `Type.FromJSON` and `Type.Encode`, `haus.ToHausJSON`, `FromHausJSON`, `ImportJSON` |
| JVM | [`jvm-runner --json MODE`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `SchemaType.decode` and `toJson`, `fromJson` and `encode`, `HausJson.toHausJson`, `fromHausJson`, `importJson` |
| Swift | [`swift-runner --json MODE`](swift-runner/Sources/swift-runner/Lines.swift): `SchemaType.decode` and `toJSON`, `fromJSON` and `encode`, `toHausJSON`, `fromHausJSON`, `importJSON` |
| Zig | [`zig-runner --json MODE`](../zig/test/fuzz_schema.zig): `decoding.decode` and `json.toJson`, `json.fromJson` and `decoding.encode`, `json.toHausJson`, `fromHausJson`, `importJson` |
| Blood | [`blood-runner --json MODE`](../blood/fuzz/lines.blood): `decode_value_with` and `to_schema_json`, `from_schema_json_bytes` and `encode_decoded`, `to_haus_json`, `from_haus_json_bytes`, `import_json_bytes` |

Every runner prints an error as `err <place> <code> <reason>`: the place in
the value (`$.items[2].price`), `$` for an error in the JSON text, and `-` for
no code (haus text that isn't one value). Which of several errors comes first
isn't fixed ([who judges](#who-judges-values-json-and-every-error)). Some cases of `read` and `haus-json-read`
are JSON that Lean accepts with one thing changed at one place (`slipJ` in
`json-gen.ts`): they have one mistake, so there the place is compared too.
Only that of `nesting-too-deep` isn't (informative, §16.3).
`write` and `read` begin with a complete list, not random cases: every kind of
container and link of [`schema/depth.schema.haus`](schema/depth.schema.haus)
at the depth limit and one level beyond ([`src/plain/json-depth.ts`](src/plain/json-depth.ts)).

### Formatters

`format` tests the standard layouts of spec §11 (audit item C2, phase L1
of [`spec/lean/PLAN.md`](../spec/lean/PLAN.md)). Generated documents go
through Lean's model of the formatter (`haus-ref --format-batch`, the reference)
and the TypeScript, Rust, Go, Swift, JVM, Python and Zig formatters in the pretty,
compact and minimised layouts; the values they hold go through the value writers
of TypeScript, Rust, Roc, Go, Swift, the JVM, Python and Zig, which must write what
Lean's layout writers write.

[`src/plain/format-gen.ts`](src/plain/format-gen.ts) writes documents as people do:
containers on one line or one entry per line, with comments on their own
line, after an entry's comma, before a closing bracket, between a key and
its value, inside `Tag( … )` around the braces of its record and between
top-level items (line and block comments, nested, over several lines, with
blanks at the ends of their lines); blank lines, some with blanks on them;
LF, CR LF or both; a byte order mark; streams with and without a trailing
comma; positional payloads of strings as long as 0 to 80 code points (some
of them wide: `é`, `😀`) so that lines land on both sides of the width;
block strings with blanks at the ends of lines; the spellings layouts keep
(`0xFF_ff`, `1E+05`, `x"9f86 D081"`, `-0x0`); keys with a raw U+2028. Some
inputs come from the parser fuzzer's generator or are files of the suites,
some get whitespace and comments inserted at random places (inside tokens
that mostly makes them invalid), and a few are mutated. Most batches use the
default options; some use another indentation and width (down to 0 and 0).
Every fourth batch, the second first, is formatted and written as streams
(`--stream`, spec §11: a comma after a single item too), by Lean, TypeScript
and the runners that take the flag: all of them (Roc's writers always write a
stream, so `--stream` changes nothing there). Every check below
holds for them too, a single item then with its comma.

For every input, and each layout:

| Check | |
|---|---|
| Same bytes | TypeScript, Rust, Go, Swift, the JVM and Python write the same text, or all reject the input; a crash is a finding. |
| Values | The output parses to the input's values (compared by their canonical forms, spec §12). |
| Idempotence | Formatting the output again in the same layout gives it back, in every formatter. |
| Comments | Pretty keeps every comment, in order (a CR LF in one is written as LF); compact and minimised have none. |
| Lines | Compact and minimised: one top-level item per line, each a value on its own, with a comma in a stream and none for a single item; no carriage return, U+2028 or U+2029 anywhere. |
| Minimised | No space or tab outside strings and byte strings. Formatted as pretty, it gives what compact formatted as pretty gives, and the pretty file without its comments and blank lines. |
| Trailing blanks | No pretty line ends in a space or tab outside a comment, and trimming them keeps the values. |
| Layout | Read from the output, without either formatter: keys bare when they can be; one space after `:` and `,`, one between a tag and its `{`, none before `(`; every non-empty record and array broken, each entry one level deeper than its brackets, block strings one level deeper than their entry; a positional payload inline exactly when it fits the width (in code points, with the comma after the entry) and holds no comment, block string or non-empty container; at most one blank line in a row; in a pretty stream a comma after every item and a blank line after each multi-line item that another follows. |

The value writers (no source text: numbers normalized, byte strings in
lowercase hex) are compared with Lean's layout writers
([`spec/lean/Haus/Layout`](../spec/lean/Haus/Layout): `compact`,
`minimised` and `pretty`, proven to parse back to the values), in each
layout and with the batch's indentation and width: every binding must write
each value, and the whole file or stream where it has a writer for one,
byte for byte as Lean does. Lean's text is read back without any writer too:
it holds the values and keeps the layout's rules (above), which checks the
checks.

| Writer | Each value | The file (one value alone, more each with a comma) or a stream (a comma after every value) |
|---|---|---|
| Lean (the reference) | `haus-ref --write-batch LAYOUT [--stream] DIR N`: `Layout.compact`, `minimised`, `pretty o [] 0` | the file: `compactAll`, `minimisedAll`, `prettyAll o` (with `--stream`, `stream` set) |
| TypeScript | `stringify(v, { style, indent, width })` | the file: `format(values, { style, indent, width, stream })` |
| Rust | `haus::to_string`, `to_string_minimised` (no pretty writer from values) | a stream: `haus::to_string_all` (compact), `--stream` or not |
| Roc | `Encode.to_str`, `Encode.minimised` (no pretty writer from values) | a stream: `Encode.stream`, `Encode.stream_minimised` |
| Go | `haus.FormatValue` in every layout, with every option | the file: `haus.FormatValues` (`FormatOptions.Stream` with `--stream`) |
| Swift | `stringify` in every layout | the file: `stringifyAll` |
| JVM | `Haus.write` in every layout, every option | the file: `Haus.writeAll` |
| Python | `haus.stringify` in every layout, every option (0 included) | the file: `haus.stringify_all` |
| Zig | `stringify` in every layout, every option | the file: `stringifyAll` |
| Blood | `stringify_with` in every layout, every option | the file: `stringify_all_with` |

| Formatter / writer | Runner (`DIR N`, as for the parsers; prints `ok` and the output as a JSON string, or `err …`) |
|---|---|
| TypeScript | [`src/modes/format-typescript.ts`](src/modes/format-typescript.ts): `parseDocument`, `format(values, { style, indent, width, stream, source, comments })`, `stringify` |
| Lean | `haus-ref --format-batch STYLE INDENT WIDTH [--stream] DIR N`; `haus-ref --write-batch LAYOUT [--stream] DIR N` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `ok {"values": […], "file": …}` |
| Rust | [`fuzz_runner`](../rust/haus/examples/fuzz_runner.rs) `--format STYLE --indent N --width N [--stream]`: `haus::format`; `--write STYLE [--stream]`: `ok {"values": […], "stream": …}` |
| Roc | [`runner.roc`](../roc/fuzz/runner.roc) `--write STYLE [--stream]`: `ok {"values": […], "stream": …}` (`--stream` changes nothing: its writers always write a stream) |
| Go | [`go-runner`](go/parse.go) `--format STYLE --indent N --width N [--stream]`: `haus.Format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}`, every option, 0 included |
| Swift | [`swift-runner`](swift-runner/Sources/swift-runner/main.swift) `--format STYLE --indent N --width N [--stream]`: `format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |
| JVM | [`jvm-runner`](jvm/src/main/java/org/hausfmt/fuzz/Runner.java) `--format STYLE --indent N --width N`: `Haus.format`; `--write STYLE --indent N --width N`: `ok {"values": […], "file": …}`, every option, 0 included |
| Python | [`python/fuzz/runner.py`](../python/fuzz/runner.py) `--format STYLE --indent N --width N`: `haus.format`; `--write STYLE --indent N --width N`: `ok {"values": […], "file": …}`, every option, 0 included |
| Zig | [`zig-runner`](../zig/test/fuzz_runner.zig) `--format STYLE --indent N --width N [--stream]`: `format`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |
| Blood | [`blood-runner`](../blood/fuzz/main.blood) `--format STYLE --indent N --width N [--stream]`: `format_bytes_with`; `--write STYLE --indent N --width N [--stream]`: `ok {"values": […], "file": …}` |

The rules of the last rows are in [`src/plain/format-rules.ts`](src/plain/format-rules.ts).
[`test/plain/format.test.ts`](test/plain/format.test.ts) tests them and the generator: the format suite's expected files keep
every rule, and outputs that break one are caught.

### Schema files

`schema-files` tests the schema-file checkers (spec §14): generated schema
files go through the Lean reference checker (`Haus.SchemaFile.load`) and
every binding's, which must agree on accepting or rejecting every file.

[`src/plain/schema-check-gen.ts`](src/plain/schema-check-gen.ts) writes files of one to
six definitions: records and variants (open and closed, optional and quoted
fields, record and positional payloads, spreads of the file's records and
variants), applications of the prelude's and the file's generic types,
parameters, std/time imports, attributes this version defines and ones it
doesn't, doc comments, and the formatting of data files (comments, line
breaks, CR LF, a byte order mark). In half of the files every generic type
is used by a type `Uses`, so that instances of it are checked too; recursion
may be unguarded or growing, used or not. Half of the files get one mistake
of §14: a duplicate, unknown or prelude name, a wrong arity (`Stream`'s
included), a bad parameter, duplicate fields and tags, `closed < >`, a `|`
after the last alternative, spreads of the wrong kind or of themselves (also
through nested spreads), `...r`, the attribute errors, `Stream` out of place,
unguarded and growing recursion (also in types nothing uses), the import
errors (unknown modules and names, package names, versions, whitespace in a
module, packages and files, which nothing resolves here: a well-formed
package import names `@acme/money`, as the official packages are built into
Go's `schema.Parse` (packages.md §3), which reports a package nothing gives as
`import-not-found` where Lean's checker, without a resolver, says
`import-unavailable`), the lexical errors
of data files, and nesting at the limit (128). A sixth of the rest are edited
as text, a few get invalid UTF-8.

Error codes (spec §17) are compared on the files with exactly one mistake:
the generator's mistake added to a file that every checker accepts. Which
error a file with several mistakes reports is not fixed (§17). Positions are
not compared: Lean reports none.

| Checker | Runner (`FILE` of lines `HEX`, a file's bytes as hex; prints `ok` or `err [LINE COLUMN] CODE REASON`) |
|---|---|
| Lean | `haus-ref --schema-check-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `Haus.SchemaFile.load`, no position |
| TypeScript | [`src/modes/schema-typescript.ts`](src/modes/schema-typescript.ts): `compileSchemaFile` |
| Effect | the same file: its schema builder (`compileSchemaFile` of `dist/schema-file.js`: TypeScript's parser and checker, its own schema builder) |
| Rust | [`schema-rust/src/schema_check_runner.rs`](schema-rust/src/schema_check_runner.rs): `haus_schema::Schema::parse` |
| Python | [`python/fuzz/schema_check_runner.py`](../python/fuzz/schema_check_runner.py): `haus.schema.compile_schema` |
| Go | [`go-runner --schema-check`](go/check.go): `schema.Parse` |
| Swift | [`swift-runner --schema-check`](swift-runner/Sources/swift-runner/Lines.swift): `HausSchema(bytes:)` |
| JVM | [`jvm-runner --schema-check`](jvm/src/main/java/org/hausfmt/fuzz/SchemaModes.java): `Schema.parse` |
| Zig | [`zig-runner --schema-check`](../zig/test/fuzz_schema.zig): `schema.load` |
| OCaml | [`runner.exe --schema-check`](../ocaml/fuzz/lines.ml): `Packages.compile` of the text, the official packages built in (a package nothing gives is `import-not-found`, a file `import-unavailable`) |
| Blood | [`blood-runner --schema-check`](../blood/fuzz/lines.blood): `compile_text_with_packages`, the official packages built in, as OCaml |

Roc has no schema-file checker of its own (its types are generated by
`haus-gen`, TypeScript's), so it sits out.

`schema-lists` asks the same runners about the [complete lists](#complete-lists-and-the-coverage-table).

### Values built in code

`build` tests spec §11 "Values built in code" and §12: generated value trees are given to each
binding as build instructions, built with its constructors, and written: the
canonical form, the hash and the compact writer. A value that isn't a haus
value, or is beyond the default limits of §7 (a number too long, an
exponent too large, nesting too deep), must fail when it is built, with the
code of one of its mistakes or limits; one that isn't must be built, and
writing it never fails (§11).

[`src/plain/build-gen.ts`](src/plain/build-gen.ts) generates trees of numbers (the parser's
literals and spellings such as `1E+05`, `0xFF`, `-0.0`, `1_000`,
and numbers past the number limits: 1001 digits, `1e6145`, 830 hex
digits, exponents past 64 bits), strings (escapes and controls, `U+2028`, `U+FEFF`, astral and
combining characters), byte strings, keys (`""`, `__proto__`, NFC and NFD
`é`), tags, and chains of containers 128 to 1000 deep. Half of them then get
one mistake or several: a literal that isn't one (`01`, `NaN`, `" 1"`, `1.`,
`１`, mutated literals), a lone surrogate in a string or a key, a key
twice, a tag that isn't one (`lower`, `A-B`, `É`, one with a lone
surrogate). Every runner must build the value or every runner refuse it,
and those that build it must write the same canonical form, hash and text.
The generator knows the spec's answer and checks it too: from the tree it
finds every mistake and every limit the value breaks (the number limits on
the normalized literal, the depth as §7 counts a value built in code), so a
value with none is built, and one with any is refused by each runner with
one of their codes. Which one is not fixed when there are several (§11,
§17), so a runner agrees when its code is in that set. A key with an
unpaired surrogate that is there twice is both `cannot-encode` and
`duplicate-key`; a tag with a lone surrogate is `invalid-tag` only (§11).

The instructions, one value per line in prefix order: `n:HEX` a number from
a literal's text, `s:HEX` a string, `b:HEX` a byte string, `a:N` an array of
the N values that follow, `r:N` a record of N fields (`k:HEX` and a value
each), `v:HEX:N` a variant with N arguments. Text is hex of generalized
UTF-8, a lone surrogate as the three bytes UTF-8 would give it. A runner
prints `err CODE` if a constructor rejects the value, else `ok C H W`, each
`!CODE` if it fails or `-` if the binding has no such operation (Swift's hash
where there is no CryptoKit, on Linux: not compared), or `na` if its strings
can't hold the text.

| Constructors | Runner |
|---|---|
| Lean | [`src/api/lean-built.ts`](src/api/lean-built.ts): its own constructors, on the value written as text or as self-describing JSON |
| TypeScript | [`src/typescript/build.ts`](src/typescript/build.ts), and for what no line can say [`src/api/typescript.ts`](src/api/typescript.ts): `num`, `str`, `bytes`, `arr`, `rec`, `variant`; `canonical`, `hash`, `stringify` |
| Rust | [`schema-rust/src/build_runner.rs`](schema-rust/src/build_runner.rs): `Value::number`, `Value::record`, `Value::variant`; `canonical`, `hash`, `to_string` (`na` for a lone surrogate) |
| Python | [`python/fuzz/api_runner.py --build`](../python/fuzz/api_runner.py): `Number`, `String`, `Bytes`, `Array`, `Record`, `Variant`; `canonical`, `hash`, `stringify` |
| Go | [`go-runner --build`](go/api.go): `ParseNumber`, `NewRecord`, `NewTag`, `String`; `Canonical`, `Hash`, `FormatValue` (a lone surrogate's bytes are a `String` that isn't UTF-8) |
| JVM | [`jvm-runner --build`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Value.number`, `string`, `bytes`, `array`, `record`, `variant`; `Haus.canonical`, `hash`, `write` |
| Zig | [`zig-runner --build`](../zig/test/fuzz_api.zig): the C ABI's builders `haus_new_number`, `_string`, `_bytes`, `_array`, `_record`, `_variant`; `haus_value_canonical`, `haus_value_hash`, `haus_stringify` (a lone surrogate's bytes are a string that isn't UTF-8: `cannot-encode`) |
| Zig (`zig-value`) | [`zig-runner --build-value`](../zig/test/fuzz_api.zig): Zig's own constructors, `haus.values.number`, `string`, `bytes`, `array`, `record`, `variant`; `canonical`, `hash`, `stringify` |
| Swift | [`swift-runner --build`](swift-runner/Sources/swift-runner/Api.swift): `HausNumber(_:)`, `HausValue.array(_:)`, `HausRecord(_:)`, `HausValue.variant(_:_:)`; `canonical`, `hash` (`-` without CryptoKit), `stringify` (`na` for a lone surrogate) |
| Roc | [`runner.roc --build`](../roc/fuzz/runner.roc): `Value.num`, `text`, `bytes`, `arr`, `rec`, `tag`; `Encode.canonical`, `hash`, `to_str` (`na` for a lone surrogate) |
| Blood | [`blood-runner --build`](../blood/fuzz/lines.blood): `Value.number`, `string`, `bytes`, `array`, `record`, `variant`; `canonical`, `hash`, `stringify` (`na` for a lone surrogate) |

### Relative imports

`imports` tests relative imports on real file trees (spec §13.3,
"Resolution", "The root", "Files read"): each case is a small tree of schema
files written into a directory of its own under `$TMPDIR`, and each binding
builds the schema of its entry file with no packages. They must agree with
each other on the outcome (built with the same own and imported type names,
or the error code), and with the Lean resolver on a model of the same tree
(`haus-ref --packages-batch`, the cases in the package suite's format). Unix
only: on Windows it skips (links).

[`src/plain/imports-gen.ts`](src/plain/imports-gen.ts) puts one to four schema files in the
entry file's directory, below it, above it, beside it and outside it, which
import each other with `./` and `../` paths (a cycle now and then), and
misspells some imports: a name in another case (`Common`, `Lib` beside
`lib`: macOS file systems ignore case), a name in another script, a `/` at
the end, `//`, a `.` or `..` inside, `./` or `../` alone, `.schema.haus`
added, a bare word, too many `..`. Some trees have links: a directory link on
an import's path, a file link as the imported file, a dangling one, the entry
file or its directory reached through a link. Some have a package's directory
(an import into it is `package-path`) or a directory named `x.schema.haus`.
Most builds get a `root` option: an ancestor of the entry file, one reached
through a link, or a directory that doesn't contain the entry file. Codes are
compared where a tree has at most one import that may fail (which mistake a
file with several reports first is not fixed, §17).

A runner reads lines `ENTRY ROOT` (absolute paths as hex of UTF-8, `-` for no
root option) and prints `ok OWN IMPORTED` (type names, sorted, joined by `,`)
or `err CODE`.

| Loader | Runner |
|---|---|
| Lean | `haus-ref --packages-batch FILE` ([`spec/lean/Main.lean`](../spec/lean/Main.lean)): `Packages.resolveIn` on the case's tree; `ok` or `err CODE` (no type names) |
| TypeScript | [`src/api/typescript.ts`](src/api/typescript.ts): `schemaFileAt` with `nodeFiles` (`@haus-fmt/haus/node`) and `parseSchemaFile` |
| Effect | the same file: its own reader of files and schema builder |
| Rust | [`schema-rust/src/import_runner.rs`](schema-rust/src/import_runner.rs): `Schema::load_with` |
| Python | [`python/fuzz/api_runner.py --imports`](../python/fuzz/api_runner.py): `haus.schema.load_schema` |
| Go | [`go-runner --imports`](go/api.go): `schema.Load` |
| JVM | [`jvm-runner --imports`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Schema.load` |
| Zig | [`zig-runner --imports`](../zig/test/fuzz_api.zig): `packages.build` with the `root` option; the root schema's `defs` and `imported` |
| Swift | [`swift-runner --imports`](swift-runner/Sources/swift-runner/Api.swift): `HausSources.read(_:root:)` and `HausSchema.compile`; `definitions` and `imported` |

Roc has no schema loader of its own (its types are generated by `haus-gen`), and Blood
reads no files (a program gives it the texts), so they sit out.

### String APIs

`strings` tests the APIs that take the language's string instead of bytes
(spec §4 "Host strings", §11, §12), in the bindings whose strings
can hold an unpaired surrogate: TypeScript and Effect (UTF-16), Python
(`str`) and the JVM (UTF-16). Rust, Go, Swift, Roc and Zig strings are UTF-8
or bytes and can't hold one; the modes that read bytes cover them. Generated data
files, schema files and JSON get lone surrogates put anywhere in them (in
strings, keys, comments, between tokens), a pair now and then, or none, and
go through the parser (`P`), the formatter (`F`), the schema-file reader
(`S`) and the JSON import (`J`); strings with them are built into a string, a
key and a tag and written (`W`). The runners must agree, and with the spec:
text with an unpaired surrogate is `invalid-utf8`, at the surrogate's place,
when read; a value holding one is `cannot-encode` when written, hashed or put
in canonical form (or its constructor rejects it so), and a tag holding one is
`invalid-tag`.

A runner reads lines `KIND HEX`, the text as hex of its UTF-16 code units (big-endian), and prints one line per case:

| Kind | Prints |
|---|---|
| `P` (parse) | `ok C1,C2,…` (each value's canonical form, hex of UTF-8) or `err LINE COLUMN CODE` |
| `F` (format) | `ok HEX` (the pretty layout, hex of UTF-8) or `err LINE COLUMN CODE` |
| `S` (schema) | `ok` or `err LINE COLUMN CODE` |
| `J` (JSON) | `ok C` (the canonical form of the imported value) or `err CODE` |
| `W` (values) | `ok R R R`: the text as a string, as a record's key and as a tag, each built and then written; `R` is `C/H/W`, the outcomes of canonical, hash and the compact writer, each `ok` or the code, or `!CODE` when the constructor rejects it |

| String API | Runner |
|---|---|
| TypeScript | [`src/api/typescript.ts`](src/api/typescript.ts): `parseAll`, `parseDocument` and `format`, `compileSchemaFile`, `importJson`; `str`, `rec`, `variant` with `canonical` and `stringify` |
| Effect | the same file: its schema builder, `compileSchemaFile` of `dist/schema-file.js` (`S` only) |
| Python | [`python/fuzz/api_runner.py --strings`](../python/fuzz/api_runner.py): `parse_all`, `format`, `compile_schema`, `import_json`; `String`, `Record`, `Variant` with `canonical`, `hash`, `stringify` |
| JVM | [`jvm-runner --strings`](jvm/src/main/java/org/hausfmt/fuzz/ApiModes.java): `Haus.parseAll(String)`, `Haus.format(String, …)`, `Schema.parse(String)`, `HausJson.importJson(String)`; `Value.string`, `record`, `variant` with `Haus.canonical`, `hash`, `write` |

### Where Zig, Swift, Roc and Blood sit out

Each of them runs in every mode its library has the API for:

| Mode | Zig | Swift | Roc | Blood |
|---|---|---|---|---|
| `--build` | yes, twice: the C ABI's builders, and a `Value` made directly (`zig-value`) | yes | yes | yes |
| `--imports` | yes | yes | no schema loader (types generated by `haus-gen`) | the binding reads no files |
| `--strings` | strings are bytes: the other modes cover a lone surrogate's bytes (`cannot-encode`) | strings are Unicode scalars | `Str` is UTF-8 | `str` is UTF-8 |
| `--schema-check` | yes | yes | no schema-file checker | yes |
| `--format` | yes | yes | writers only (`--write`): no formatter of documents, no pretty writer | yes |
| rules | yes (the batch format's runner) | yes (`haus-rule-runner`, which `fuzz/build.sh swift` builds) | yes (`roc/scripts/rule-runner.sh`) | yes (`blood-runner --rules`) |

Zig's constructors (`haus_new_number` and `haus.values.number`) read a
literal's exponent of any length (saturated) and refuse one past the limit
when the number is built, with `exponent-too-large` (§11).

### Limits

`limits` gives every case limits of its own (spec §7), where the other modes run with the default ones. First a complete list:
each limit at 0 to 3, around its default and at the largest value, with inputs exactly at the limit and one beyond. Then
short texts read as streams with a text limit around their length. Then short JSON texts, most of them wrong, with the
default limits ([`src/plain/json-texts.ts`](src/plain/json-texts.ts)), for the line and column of each error. Then random
values, each with a limit at its size or one below. What is right is worked out from how the case was made
([`src/plain/limits-gen.ts`](src/plain/limits-gen.ts)), and Lean must agree. A supported depth (§7.3) is each binding's own.
`big-limits` has texts around 16 Mi characters.

A runner reads lines `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`:

| Kind | Does |
|---|---|
| `parse` | reads one haus value |
| `stream` | reads a stream, in pieces |
| `json-read` | reads self-describing JSON (§16.2) |
| `json-import` | imports JSON (§16.1) |
| `json-lines` | reads self-describing JSON Lines |
| `write` | reads one value with the default limits, and encodes it as an `Any` with the case's |

and prints `ok` with the canonical forms, a comma between two; `err PLACE CODE REASON`, `PLACE` being `LINE:COLUMN` for
`parse` and `stream`, else a path, and after it `:LINE:COLUMN` where the error has one; or `skip` when its binding can't be
given the limits, or takes text where the bytes are none.

Left out: limits of 0 where a binding takes 0 for the default (Go) or refuses it (the JVM's number and text limits), and JSON
in OCaml, which has none.
