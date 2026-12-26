## Speed of the haus Roc package, on the corpus `bench convert` exported
## (bench/.out/<source>/corpus), the same documents every other language
## reads. The tasks, the checks before the timing and the settings are those
## of the other languages (../../README.md, "Speed (Roc)"), without a JSON
## library: Roc's `Json` reads JSON into the types of a program, and has no
## type for any JSON. Results: bench/.out/<source>/speed-roc.json.
##
##     node gen.ts && roc build --output=build/speed main.roc && ./build/speed
app [main!] {
	gen: "gen/main.roc",
	haus: "../../../roc/package/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.Cmd
import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Path
import pf.Stderr
import pf.Stdout
import haus.Encode
import haus.JsonValue
import haus.Value
import gen.Typed

main! : List(OsStr) => Try({}, _)
main! = |_args| {
	match run!() {
		Ok({}) => Ok({})
		Err(Stopped(reason)) => {
			Stderr.line!("error: ${reason}")?
			Err(Exit(1))
		}
	}
}

run! : () => Try({}, [Stopped(Str)])
run! = || {
	settings = read_settings!()?
	machine = read_machine!()?
	for source in settings.sources {
		bench!(settings, machine, source)?
	}
	Ok({})
}

# ── settings ─────────────────────────────────────────────────

Settings : {
	out : Str,
	sources : List(Str),
	time_ms : U64,
	warmup_ms : U64,
	quick : Bool,

	## Only these tasks, by id (all when empty); then no results are written.
	tasks : List(Str),

	## Results as `speed-roc.<tag>.json`, for comparing two builds; "" for none.
	tag : Str,
}

## Not measured: public GitHub events with user names in them (personal data).
excluded : Str
excluded = "gh-archive"

## The settings, from the environment (HAUS_BENCH_*): the other languages'
## names. The benchmark is run in its own directory.
read_settings! : () => Try(Settings, [Stopped(Str)])
read_settings! = || {
	manifest = read_value!("../../sources.haus")?
	all = items(manifest, "corpus")?.map_try(|source| text(source, "name"))?
	sources = match variable!("HAUS_BENCH_SOURCES") {
		"" => all.keep_if(|name| name != excluded)
		names => names.split_on(",")
	}
	for name in sources {
		if name == excluded {
			return stop("${name} is not measured: personal data")
		}
		if !all.contains(name) {
			return stop("no corpus source ${name} in sources.haus")
		}
	}
	quick = match variable!("HAUS_BENCH_QUICK") {
		"" => False
		"0" => False
		_ => True
	}
	Ok({
		out: or_default(variable!("HAUS_BENCH_OUT"), "../../.out"),
		sources,
		time_ms: number(or_default(variable!("HAUS_BENCH_TIME_MS"), if (quick) "300" else "3000"))?,
		warmup_ms: number(or_default(variable!("HAUS_BENCH_WARMUP_MS"), if (quick) "100" else "1000"))?,
		quick,
		tasks: match variable!("HAUS_BENCH_TASKS") {
			"" => []
			ids => ids.split_on(",")
		},
		tag: variable!("HAUS_BENCH_TAG"),
	})
}

variable! : Str => Str
variable! = |name| Env.var_str!(OsStr.from_str(name)) ?? ""

or_default : Str, Str -> Str
or_default = |value, default| if (value == "") default else value

number : Str -> Try(U64, [Stopped(Str)])
number = |digits| U64.from_str(digits).map_err(|_| Stopped("not a number: ${digits}"))

stop : Str -> Try(_, [Stopped(Str)])
stop = |reason| Err(Stopped(reason))

# ── files ────────────────────────────────────────────────────

read! : Str => Try(Str, [Stopped(Str)])
read! = |path| Path.read_utf8!(Path.utf8(path)).map_err(|e| Stopped("${path}: ${Str.inspect(e)}"))

read_value! : Str => Try(Value, [Stopped(Str)])
read_value! = |path| parsed(path, read!(path)?)

parsed : Str, Str -> Try(Value, [Stopped(Str)])
parsed = |what, source| Value.parse(source).map_err(|e| Stopped("${what}: ${e.reason}"))

field : Value, Str -> Try(Value, [Stopped(Str)])
field = |record, key| match record.view() {
	Rec(fields) => match fields.find_first(|(name, _)| name == key) {
		Ok((_, value)) => Ok(value)
		Err(_) => stop("no field ${key}")
	}
	_ => stop("no record with ${key}")
}

text : Value, Str -> Try(Str, [Stopped(Str)])
text = |record, key| match field(record, key)?.view() {
	Text(s) => Ok(s)
	_ => stop("${key} is no string")
}

items : Value, Str -> Try(List(Value), [Stopped(Str)])
items = |record, key| match field(record, key)?.view() {
	Arr(values) => Ok(values)
	_ => stop("${key} is no array")
}

# ── the corpus ───────────────────────────────────────────────

Document : {
	id : Str,

	## Minimised haus, the wire form.
	haus : Str,
	value : Value,

	## The number of its type (gen.ts), and the value decoded with it.
	type : U64,
	decoded : Typed.Document,
}

Corpus : {
	documents : List(Document),
	values : List(Value),

	## Every document as one haus stream.
	all : Str,

	## Whether the source has decoders: haus-gen can refuse its schema.
	typed : Bool,
}

## The documents, parsed, decoded and checked once: what is timed gives the
## right values.
load! : Settings, Str => Try(Corpus, [Stopped(Str)])
load! = |settings, source| {
	dir = "${settings.out}/${source}/corpus"
	entries = items(read_value!("${dir}/index.haus")?, "documents")?
	var $documents = []
	var $typed = True
	for entry in entries {
		id = text(entry, "id")?
		file = "${dir}/${text(entry, "file")?}"
		haus = read!("${file}.haus")?
		value = parsed(id, haus)?
		pretty = parsed(id, read!("${file}.pretty.haus")?)?
		if Encode.minimised(value) != haus {
			return stop("${id}: parse, then minimised, is not the same text")
		}
		if !Encode.equals(pretty, value) {
			return stop("${id}: the pretty text reads as another value")
		}
		(type, decoded) = match Typed.type_of(source, text(entry, "root")?) {
			Ok(known) => {
				document = Typed.decode(known, value).map_err(|e| Stopped("${id}: ${e.reason}"))?
				back = parsed(id, typed_write(document))?
				_ = Typed.decode(known, back).map_err(|e| Stopped("${id}: the typed write: ${e.reason}"))?
				(known, document)
			}
			Err(NoDecoder) => {
				$typed = False
				(0, NoType)
			}
		}
		$documents = $documents.append({ id, haus, value, type, decoded })
	}
	if $documents.is_empty() {
		return stop("${source}: no documents: run convert first")
	}
	values = $documents.map(|d| d.value)
	all = read!("${dir}/all.haus")?
	stream = Value.parse_all(all).map_err(|e| Stopped("all.haus: ${e.reason}"))?
	if stream.len() != values.len() or !List.map2(stream, values, Encode.equals).all(|same| same) {
		return stop("the haus corpus stream reads as other values")
	}
	if Encode.stream_minimised(values) != all {
		return stop("the haus corpus stream isn't what stream_minimised writes for the documents")
	}
	Ok({ documents: $documents, values, all, typed: $typed })
}

## The typed write: the decoded value encoded, written minimised. Empty for a
## mistake: `load!` reads every text back once.
typed_write : Typed.Document -> Str
typed_write = |decoded| match Typed.encode(decoded) {
	Ok(value) => Encode.minimised(value)
	Err(_) => ""
}

# ── the tasks ────────────────────────────────────────────────

Work : [ParseCorpus, ParseDocs, TypedCorpus, TypedDocs, WriteCorpus, WriteMinimised, WriteCompact, WriteTyped]

Task : {
	id : Str,
	group : Str,
	input : Str,

	## The library calls, as the report shows them.
	impl : Str,
	work : Work,
}

## The haus tasks, in the other languages' order.
tasks : List(Task)
tasks = [
	{ id: "parse-corpus-haus", group: "parse", input: "corpus", impl: "Value.parse_all", work: ParseCorpus },
	{ id: "parse-doc-haus", group: "parse", input: "per doc", impl: "Value.parse", work: ParseDocs },
	{ id: "typed-corpus-haus", group: "typed", input: "corpus", impl: "Value.parse_all + generated decoder", work: TypedCorpus },
	{ id: "typed-doc-haus", group: "typed", input: "per doc", impl: "Decode.one + generated decoder", work: TypedDocs },
	{ id: "write-corpus-haus", group: "write", input: "corpus", impl: "Encode.stream_minimised", work: WriteCorpus },
	{ id: "write-doc-haus-minimised", group: "write", input: "per doc", impl: "Encode.minimised", work: WriteMinimised },
	{ id: "write-doc-haus-compact", group: "write", input: "per doc", impl: "Encode.to_str (compact)", work: WriteCompact },
	{ id: "write-doc-haus-typed", group: "write", input: "per doc", impl: "generated encoder + Encode.minimised (typed)", work: WriteTyped },
]

is_typed : Task -> Bool
is_typed = |task| match task.work {
	TypedCorpus => True
	TypedDocs => True
	WriteTyped => True
	_ => False
}

## Runs a task on every document. It gives a size, which goes into the
## checksum, so no run can be left out.
perform : Work, Corpus -> U64
perform = |work, corpus| match work {
	ParseCorpus => match Value.parse_all(corpus.all) {
		Ok(values) => values.len()
		Err(_) => 0
	}
	ParseDocs => sum(corpus.documents, |d| count(Value.parse(d.haus)))
	TypedCorpus => match Value.parse_all(corpus.all) {
		Ok(values) => List.map2(values, corpus.documents, |value, d| count(Typed.decode(d.type, value))).fold(0, |n, x| n + x)
		Err(_) => 0
	}
	TypedDocs => sum(corpus.documents, |d| count(Typed.parse(d.type, d.haus)))
	WriteCorpus => size(Encode.stream_minimised(corpus.values))
	WriteMinimised => sum(corpus.documents, |d| size(Encode.minimised(d.value)))
	WriteCompact => sum(corpus.documents, |d| size(Encode.to_str(d.value)))
	WriteTyped => sum(corpus.documents, |d| size(typed_write(d.decoded)))
}

sum : List(a), (a -> U64) -> U64
sum = |xs, f| xs.fold(0, |n, x| n + f(x))

count : Try(_, _) -> U64
count = |result| if (result.is_ok()) 1 else 0

size : Str -> U64
size = |s| s.count_utf8_bytes()

## The bytes that one run reads or writes.
bytes_of : Work, Corpus -> U64
bytes_of = |work, corpus| match work {
	ParseCorpus => size(corpus.all)
	TypedCorpus => size(corpus.all)
	ParseDocs => sum(corpus.documents, |d| size(d.haus))
	TypedDocs => sum(corpus.documents, |d| size(d.haus))
	writing => perform(writing, corpus)
}

# ── timing ───────────────────────────────────────────────────

Row : { task : Task, bytes : U64, docs : U64, mean_ms : F64, p75_ms : F64, p99_ms : F64, samples : U64, checksum : U64 }

## The time of `n` runs, in milliseconds, and the sum of their sizes.
time! : Work, Corpus, U64 => (F64, U64)
time! = |work, corpus, n| {
	start = Monotonic.now!()
	var $sum = 0
	var $i = 0
	while $i < n {
		$sum = $sum + perform(work, corpus)
		$i = $i + 1
	}
	(milliseconds!(start), $sum)
}

milliseconds! : Monotonic => F64
milliseconds! = |start| start.elapsed!().to_nanos().to_f64() / 1000000

## Times a task: warm-up for `warmup_ms`, then samples of equal batches that
## together take about `time_ms`. The mean is the total time over the total
## runs; p75 and p99 are over the samples, each the mean of its batch.
measure! : Settings, Corpus, Task => Row
measure! = |settings, corpus, task| {
	start = Monotonic.now!()
	var $runs = 0
	var $sum = 0
	var $elapsed = 0
	while $runs == 0 or $elapsed < settings.warmup_ms.to_f64() {
		(_, sizes) = time!(task.work, corpus, 1)
		$sum = $sum + sizes
		$runs = $runs + 1
		$elapsed = milliseconds!(start)
	}
	samples = if (settings.quick) 10 else 30
	per_run = $elapsed / $runs.to_f64()
	batch = U64.max(1, (settings.time_ms.to_f64() / samples.to_f64() / per_run).round_to_u64_try() ?? 1)
	var $means = []
	while $means.len() < samples {
		(ms, sizes) = time!(task.work, corpus, batch)
		$sum = $sum + sizes
		$means = $means.append(ms / batch.to_f64())
	}
	sorted = $means.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)
	{
		task,
		bytes: bytes_of(task.work, corpus),
		docs: corpus.documents.len(),
		mean_ms: $means.fold(0, |total, x| total + x) / samples.to_f64(),
		p75_ms: quantile(sorted, 0.75),
		p99_ms: quantile(sorted, 0.99),
		samples,
		checksum: $sum,
	}
}

## The `q` quantile of sorted values, interpolated between the nearest ranks.
quantile : List(F64), F64 -> F64
quantile = |sorted, q| {
	place = q * (sorted.len() - 1).to_f64()
	low = place.floor_to_u64_try() ?? 0
	a = sorted.get(low) ?? 0
	b = sorted.get(low + 1) ?? a
	a + (b - a) * (place - low.to_f64())
}

mb_s : Row -> F64
mb_s = |r| r.bytes.to_f64() / 1000 / r.mean_ms

us_per_doc : Row -> F64
us_per_doc = |r| r.mean_ms * 1000 / r.docs.to_f64()

# ── the results ──────────────────────────────────────────────

Machine : { cpu : Str, cores : Str, memory_gb : Str, os : Str, roc : Str }

## The machine (../machine.sh) and the compiler on the PATH, which built this.
read_machine! : () => Try(Machine, [Stopped(Str)])
read_machine! = || {
	lines = output!("sh", ["../machine.sh"])?.trim().split_on("\n")
	version = output!("roc", ["version"])?.trim()
	match lines {
		[cpu, cores, memory_gb, os] => Ok({ cpu, cores, memory_gb, os, roc: version.replace_each("Roc compiler version ", "") })
		_ => stop("../machine.sh: ${Str.join_with(lines, " | ")}")
	}
}

output! : Str, List(Str) => Try(Str, [Stopped(Str)])
output! = |program, args|
	Cmd.capture!(OsStr.from_str(program), args.map(OsStr.from_str)).map_err(|e| Stopped("${program}: ${Str.inspect(e)}"))

bench! : Settings, Machine, Str => Try({}, [Stopped(Str)])
bench! = |settings, machine, source| {
	corpus = load!(settings, source)?
	here = tasks.keep_if(|t| corpus.typed or !is_typed(t))
	chosen = here.keep_if(|t| settings.tasks.is_empty() or settings.tasks.contains(t.id))
	if chosen.is_empty() {
		return stop("no task of these: the ids are ${Str.join_with(here.map(|t| t.id), ", ")}")
	}
	print!("\n${source}: ${machine.cpu}, roc ${machine.roc}${if (settings.quick) " (quick)" else ""}")?
	if !corpus.typed {
		print!("${source}: no decoders were generated: without the typed tasks (gen.ts says why)")?
	}
	var $rows = []
	for task in chosen {
		row = measure!(settings, corpus, task)
		print!("${task.group} | ${task.input} | ${task.impl}: ${rounded(mb_s(row))} MB/s, ${rounded(us_per_doc(row))} µs/doc")?
		if row.checksum == 0 {
			return stop("${source}: ${task.id} did nothing")
		}
		$rows = $rows.append(row)
	}
	if !settings.tasks.is_empty() {
		return print!("${source}: only some tasks (HAUS_BENCH_TASKS): no results written")
	}
	path = "${settings.out}/${source}/speed-roc${if (settings.tag == "") "" else ".${settings.tag}"}.json"
	json = JsonValue.to_str(results(settings, machine, corpus, $rows)).map_err(|e| Stopped("the results: ${e.reason}"))?
	Path.write_utf8!(Path.utf8(path), "${json}\n").map_err(|e| Stopped("${path}: ${Str.inspect(e)}"))?
	print!("wrote ${path}")
}

print! : Str => Try({}, [Stopped(Str)])
print! = |line| Stdout.line!(line).map_err(|e| Stopped("stdout: ${Str.inspect(e)}"))

## A number with two decimals.
rounded : F64 -> Str
rounded = |x| {
	hundredths = (x * 100).round_to_u64_try() ?? 0
	rest = hundredths % 100
	"${(hundredths // 100).to_str()}.${if (rest < 10) "0" else ""}${rest.to_str()}"
}

## `speed-roc.json`: the shape every language writes (`SpeedOut` in
## bench/size/src/results.ts), so `bench report` puts them side by side.
results : Settings, Machine, Corpus, List(Row) -> JsonValue
results = |settings, machine, corpus, rows| {
	# Each task once, on its own: the same sum in every run of the benchmark.
	checksum = sum(rows, |r| perform(r.task.work, corpus))
	Object([
		("lang", String("roc")),
		("harness", String("own timer (basic-cli's Monotonic): warm-up, then equal batches")),
		(
			"machine",
			Object([
				("cpu", String(machine.cpu)),
				("cores", Number(machine.cores)),
				("memory_gb", Number(machine.memory_gb)),
				("os", String(machine.os)),
				("runtime", String("roc ${machine.roc} (speed)")),
				("gc", Boolean(False)),
			]),
		),
		(
			"options",
			Object([
				("time_ms", natural(settings.time_ms)),
				("warmup_ms", natural(settings.warmup_ms)),
				("quick", Boolean(settings.quick)),
			]),
		),
		("documents", Array(corpus.documents.map(|d| String(d.id)))),
		("jsonNotStable", natural(0)),
		("rows", Array(rows.map(row_json))),
		("checksum", natural(checksum)),
	])
}

row_json : Row -> JsonValue
row_json = |r| Object([
	("group", String(r.task.group)),
	("input", String(r.task.input)),
	("format", String("haus")),
	("impl", String(r.task.impl)),
	("bytes", natural(r.bytes)),
	("docs", natural(r.docs)),
	("hz", Number((1000 / r.mean_ms).to_str())),
	("mean_ms", Number(r.mean_ms.to_str())),
	("p75_ms", Number(r.p75_ms.to_str())),
	("p99_ms", Number(r.p99_ms.to_str())),
	("samples", natural(r.samples)),
	("mb_s", Number(mb_s(r).to_str())),
	("us_per_doc", Number(us_per_doc(r).to_str())),
])

natural : U64 -> JsonValue
natural = |n| Number(n.to_str())
