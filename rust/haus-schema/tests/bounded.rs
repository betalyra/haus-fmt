//! Schemas and data written to cost more than they say (spec §9, item 2;
//! §14, "The work of loading"; §15, "The cost of decoding"). Where it can be,
//! the work is counted: the bytes a thread allocates, all together and at once.

use haus::{ErrorCode as Code, Limits};
use haus_schema::{CheckOptions, EncodeOptions, Issue, MAX_HINTS, MAX_WARNINGS, Schema, Severity, Sources};
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::time::{Duration, Instant};

/// The system's allocator, counting for each thread the bytes allocated
/// since it started, those allocated now, and the most at once.
struct Counting;

thread_local! {
    static COUNT: Cell<(usize, isize, isize)> = const { Cell::new((0, 0, 0)) };
}

// SAFETY: every call goes to the system's allocator unchanged.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let (all, now, most) = COUNT.get();
        let now = now + layout.size() as isize;
        COUNT.set((all + layout.size(), now, most.max(now)));
        // SAFETY: the caller's promises are passed on.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, at: *mut u8, layout: Layout) {
        let (all, now, most) = COUNT.get();
        COUNT.set((all, now - layout.size() as isize, most));
        // SAFETY: the caller's promises are passed on.
        unsafe { System.dealloc(at, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

/// What `f` gives, the bytes it allocates, and the most of them at once.
fn counted<T>(f: impl FnOnce() -> T) -> (T, usize, usize) {
    let (all, now, _) = COUNT.get();
    COUNT.set((all, now, now));
    let out = f();
    let (after, _, most) = COUNT.get();
    (out, after - all, (most - now) as usize)
}

fn load(text: &str) -> Schema {
    Schema::parse(text).unwrap_or_else(|e| panic!("{e}"))
}

/// The least time of a few runs of `f`: the machine may be busy.
fn time<T>(mut f: impl FnMut() -> T) -> Duration {
    let run = |_| {
        let start = Instant::now();
        f();
        start.elapsed()
    };
    (0..5).map(run).min().unwrap_or_default()
}

fn list<T: ToString>(n: usize, item: impl Fn(usize) -> T) -> String {
    (0..n).map(|i| item(i).to_string()).collect::<Vec<_>>().join(",")
}

/// `f` on a thread with a stack of `kib` KiB.
fn on_a_stack_of(kib: usize, f: impl FnOnce() + Send + 'static) {
    let thread = std::thread::Builder::new().stack_size(kib << 10).spawn(f).expect("spawns");
    thread.join().expect("no stack overflow, and no failure");
}

/// The tags that edges cross are shared: written out, a clause of 95
/// captures that may be empty would take 14 MB.
#[test]
fn captures_that_may_be_empty_take_little_memory() {
    let letter = |i: u32| char::from_u32(0x4e00 + i).unwrap();
    let captures: String =
        (0..95).map(|i| format!("{{c{i}: \"{}\"?}} \"{}\"? ", letter(2 * i), letter(2 * i + 1))).collect();
    let clause = |i: usize| {
        format!(
            "type T{i} = closed < T{i} String > by \"t\" where T{i}(s): s is {captures} ok T{i}(\"\") bad T{i}(\"x\")\n"
        )
    };
    let text: String = (0..10).map(clause).collect();
    let (schema, _, most) = counted(|| load(&text));
    assert!(most < 15 << 20, "{most} bytes");
    let value = haus::parse_one(&format!("T9(\"{}{}\")", letter(4), letter(189))).unwrap();
    assert!(schema.decode("T9", &value).is_ok());
}

// ── hints and messages ───────────────────────────────────────

/// Past the 200 hints that are shown, one is counted, and nothing is made for it.
#[test]
fn a_hint_that_is_not_shown_costs_nothing() {
    let tags: Vec<String> = (0..100).map(|i| format!("T{}{i:03}", "ab".repeat(30))).collect();
    let keys: Vec<String> = (0..100).map(|i| format!("t{}{i:03}?: Int", "ab".repeat(30))).collect();
    let why = "w".repeat(512);
    let schema = load(&format!(
        "type Tags = Array < {} >\ntype Keys = Array {{ {} }}\n\
         type Old = Array {{ @deprecated(\"{why}\") o: Int }}\ntype OldTag = Array < @deprecated(\"{why}\") O >",
        tags.join(" | "),
        keys.join(", ")
    ));
    let options = CheckOptions::default();
    let (tag, key) = (format!("X{}", "ba".repeat(31)), format!("{{ x{}: 1 }}", "ba".repeat(31)));
    for (ty, item) in [("Tags", tag.as_str()), ("Keys", &key), ("Old", "{ o: 1 }"), ("OldTag", "O")] {
        let values = |n: usize| [haus::parse_one(&format!("[{}]", list(n, |_| item))).unwrap()];
        let (few, many) = (values(MAX_HINTS), values(20 * MAX_HINTS));
        let (report, _, _) = counted(|| schema.check_report(ty, &many, &options));
        assert_eq!((report.issues.len(), report.hints_left_out), (MAX_HINTS, 19 * MAX_HINTS), "{ty}");
        // The bytes allocated are the same, whatever is left out.
        let bytes = |values: &[haus::Value]| counted(|| schema.check_report(ty, values, &options)).1;
        assert!(bytes(&many) < bytes(&few) + 100_000, "{ty}: {} and {}", bytes(&many), bytes(&few));
        let (few, many) =
            (time(|| schema.check_report(ty, &few, &options)), time(|| schema.check_report(ty, &many, &options)));
        assert!(many < 4 * few + Duration::from_millis(500), "{ty}: {few:?}, and {many:?}");
        // Decoding makes none at all.
        let (_, all, _) = counted(|| schema.decode(ty, &values(1)[0]).unwrap());
        assert!(all < 4_000, "{ty}: {all} bytes");
    }
}

/// A key of the schema or the data that is much longer than what is shown of it.
#[test]
fn a_long_key_is_cut_before_it_is_quoted() {
    let key = "k ".repeat(500_000);
    let schema =
        load(&format!("type Required = Array {{ \"{key}\": Int }}\ntype Closed = Array (closed {{ a?: Int }})"));
    let options = CheckOptions::default();
    let empty = [haus::parse_one(&format!("[{}]", list(200, |_| "{}"))).unwrap()];
    let (report, all, _) = counted(|| schema.check_report("Required", &empty, &options));
    assert_eq!(report.issues.len(), 200);
    assert!(all < 1_000_000, "{all} bytes");
    let shown = format!("missing field \"{}…", "k ".repeat(19));
    assert!(report.issues.iter().all(|i| i.message == shown), "{}", report.issues[0].message);
    // The key itself is copied once, for the issue's path.
    let unlisted = [haus::parse_one(&format!("[{{ \"{key}\": 1 }}]")).unwrap()];
    let (report, all, _) = counted(|| schema.check_report("Closed", &unlisted, &options));
    assert_eq!(report.issues[0].code, Code::UnknownField);
    assert!(all < 3 * key.len(), "{all} bytes");
}

/// Everything an issue shows of the input is escaped (spec §9, item 2), and short.
#[test]
fn messages_escape_what_they_quote() {
    let raw = |c: char| {
        c.is_control() || matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}' | '\u{2028}' | '\u{2029}')
    };
    let nasty = r"\u{202E}\u{2028}\u{7F}\u{9B}31m\u{1B}";
    let schema = load(
        "import std/time (Date)\n\
         type Int0 = Int\ntype Rec = closed { a: Int, @deprecated b?: Int }\ntype Open = { a?: Int }\n\
         type Case = < A { x: Int } | B Int >\ntype M = Maybe Int\ntype F = Float64\ntype D = Date\ntype Ints = Map Int\n\
         type Ruled = closed < R String > by \"x\" where R(s): s is digit* ok R(\"\") bad R(\"a\")\ntype S = Map (Secret Int)",
    );
    let string = format!("\"{nasty}\"");
    let data = [
        string.clone(),
        format!("A({string})"),
        format!("B({string})"),
        format!("Some({string})"),
        format!("Date({string})"),
        format!("R({string})"),
        format!("{{ {string}: 1 }}"),
        format!("{{ {string}: {string} }}"),
        format!("{{ a: {string} }}"),
        "9".repeat(900),
        format!("X{}", "x".repeat(900)),
        format!("{{ {}: 1.5 }}", "k".repeat(900)),
    ];
    let mut quoted = 0;
    for def in schema.definitions() {
        for text in &data {
            for issue in schema.check_text(&def.name, text) {
                for shown in [issue.to_string(), issue.hint().to_owned(), issue.to_json(), issue.path_string()] {
                    assert!(!shown.contains(raw), "{} {text}: {shown:?}", def.name);
                    assert!(shown.chars().count() < 700, "{} {text}: {shown}", def.name);
                }
                quoted += usize::from(issue.to_string().contains("\\u{202E}"));
            }
        }
    }
    assert!(quoted > 15, "{quoted}");
    // The names of a schema, too, however long they are.
    let name = format!("n{}", "a".repeat(5_000));
    let upper = format!("N{}", "a".repeat(5_000));
    let list = list(2_000, |i| format!("N{i}"));
    let rule = |clause: &str| format!("type T = closed < T String >\n by \"x\"\n {clause}\n ok T(\"\")\n bad T(\"\")");
    for text in [
        format!("fn {name}(x) = x\n{}", rule(&format!("where T({name}): len({name}) > 0"))),
        format!("pattern {name} = \"a\"\npattern {name} = \"a\"\n{}", rule("where T(s): 1 < 2")),
        rule(&format!("where T(s): s is {{{name}: \"a\"}} {{{name}: \"a\"}}")),
        rule(&format!("where {upper}(s): 1 < 2")),
        format!("import std/money ({list})"),
        format!("import std/{name} ({upper})"),
        format!("import @a/b@{} (X)", "9".repeat(5_000)),
        format!("type {upper} = {upper}"),
        format!("type A = {upper}"),
        format!("type {upper} a = {{ x: a }}\ntype B = {upper}"),
    ] {
        let e = Schema::parse(&text).unwrap_err();
        assert!(e.to_string().chars().count() < 700, "{e}");
    }
    let schema = load(&format!("type {upper} a = a"));
    let issues = schema.check(&upper, &[0.into()]);
    assert!(issues[0].message.chars().count() < 200, "{}", issues[0].message);
}

/// `Hunter2` in the place of `Key("Hunter2")` may be the secret itself.
#[test]
fn an_unlisted_tag_beside_a_secret_is_not_shown() {
    let schema = load(
        "type Root = { auth: closed < Key (Secret String) | None2 > }\ntype Open = { auth: < Key { k: Secret String } > }\n\
         type Plain = { auth: closed < Key String > }",
    );
    for (ty, code, severity) in
        [("Root", Code::UnknownTag, Severity::Error), ("Open", Code::UnlistedTag, Severity::Hint)]
    {
        for text in ["{ auth: Hunter2 }", "{ auth: Hunter2(\"x\") }", "{ auth: Keys }"] {
            let issues = schema.check_text(ty, text);
            let [issue] = &issues[..] else { panic!("{ty} {text}: {issues:?}") };
            assert_eq!((issue.code, issue.severity), (code, severity));
            assert_eq!(issue.visible(), haus_schema::Visible::Nothing);
            for shown in [issue.to_string(), issue.hint().to_owned(), issue.to_json(), format!("{:?}", issue.message)] {
                for word in ["Hunter", "Keys", "Did you mean"] {
                    assert!(!shown.contains(word), "{ty} {text}: {shown}");
                }
            }
        }
    }
    let e = schema.decode("Root", &haus::parse_one("{ auth: Hunter2 }").unwrap()).unwrap_err();
    assert_eq!(e.to_string(), "this tag is not allowed here: expected one of Key, None2. at $.auth");
    // Where no case holds one, it is.
    let shown = |text: &str| schema.check_text("Plain", text)[0].message.clone();
    assert_eq!(shown("{ auth: Keys }"), "Keys is not allowed here: expected one of Key. Did you mean Key?");
}

/// Of many warnings the first are made, in source order, and the others counted.
#[test]
fn warnings_are_not_made_past_their_cap() {
    // The same types, with and without what is warned about.
    let loaded = |n: usize, [rule, deprecated, unknown]: [&str; 3]| {
        let spreads = vec!["...E"; n].join(" | ");
        let fields = list(n, |i| format!("{unknown} f{i}: D"));
        let types = format!("type X = < {spreads} >\ntype Y = {{ {fields} }}");
        counted(|| load(&format!("type E = < >{rule}\n{deprecated} type D = Int\n{types}")))
    };
    for n in [1_000, 20_000] {
        let (schema, _, most) = loaded(n, [" by \"x\" where tag is upper ok A bad Ab", "@deprecated", "@a"]);
        let warnings = schema.warnings();
        assert_eq!((warnings.len(), schema.warnings_left_out()), (MAX_WARNINGS, 3 * n - MAX_WARNINGS));
        assert!(warnings.iter().all(|w| w.code() == Some(Code::SpreadDropsRule) && w.position().unwrap().0 == 3));
        assert!(warnings.is_sorted_by_key(|w| w.position()));
        let (quiet, _, least) = loaded(n, ["", "", "@deprecated"]);
        assert_eq!(quiet.warnings().len(), 0);
        assert!(most < least + 500_000, "{n}: {most} bytes, and {least} without warnings");
    }
    // Found in another order than they stand: the first are kept.
    let schema = load(&format!(
        "type X = {{ {} }}\n@deprecated type D = Int",
        list(300, |i| format!("a{i}: D, @new b{i}: Int"))
    ));
    let columns: Vec<usize> = schema.warnings().iter().map(|w| w.position().unwrap().1).collect();
    assert!(columns.is_sorted() && schema.warnings_left_out() == 400);
    assert_eq!(schema.warnings().iter().filter(|w| w.code() == Some(Code::Deprecated)).count(), MAX_WARNINGS / 2);
}

// ── rules ────────────────────────────────────────────────────

/// Types nested `depth` deep around `names` numbers, each with a rule that binds them all.
fn nested(names: usize, depth: usize, condition: &str) -> (String, String) {
    let mut schema = format!("type T0 = closed < T0 {} >\n", "Int8 ".repeat(names));
    let (mut binder, mut value) =
        (format!("T0({})", list(names, |i| format!("a{i}"))), format!("T0({})", list(names, |_| 1)));
    for i in 1..=depth {
        (binder, value) = (format!("T{i}({binder})"), format!("T{i}({value})"));
        schema += &format!(
            "type T{i} = closed < T{i} T{} > by \"x\" where {binder}: {condition} ok {value} bad {value}\n",
            i - 1
        );
    }
    (schema, value)
}

/// A binder name that no operation reads isn't bound when a value is
/// checked; and until then it takes the place of a name, not of its path.
#[test]
fn a_name_that_is_not_read_costs_nothing() {
    let (text, value) = nested(1_000, 60, "a7 == 1");
    let (schema, _, most) = counted(|| load(&text));
    assert!(most < 60 * text.len(), "{most} bytes for {}", text.len());
    for rule in schema.files()[0].rules().unwrap().program.types() {
        let case = &rule.cases[0];
        assert_eq!(case.binds.len(), 1);
        assert_eq!(case.clause.operations as usize, 1 + case.nested.len());
    }
    // The meter covers it: each type reads its nested binders and one name.
    assert!(schema.decode("T60", &haus::parse_one(&value).unwrap()).is_ok());
    let wrong = value.replacen("1,1,1,1,1,1,1,1,", "1,1,1,1,1,1,1,2,", 1);
    let e = schema.decode("T60", &haus::parse_one(&wrong).unwrap()).unwrap_err();
    assert_eq!((e.code, e.path_string()), (Code::RuleRejected, format!("${}", "[0]".repeat(59))));
}

/// Each condition of a clause, or of a named pattern, sees all its names: they are not copied for it.
#[test]
fn conditions_share_the_names_they_see() {
    let clause = |n: usize| {
        let (names, values) = (list(n, |i| format!("a{i}")), list(n, |_| "\"\""));
        let types = "String ".repeat(n);
        format!(
            "type T = closed < T {types} >\n by \"x\"\n where T({names}): {}\n ok T({values})\n bad T({values})",
            list(n, |_| "1<2")
        )
    };
    let pattern = |n: usize| {
        let captures: String = (0..n).map(|i| format!("{{a{i}: \"\"}} ")).collect();
        format!("pattern p = {captures} where {}\ntype T = Int", list(n, |_| "1<2"))
    };
    for (what, text) in [("clause", &clause as &dyn Fn(usize) -> String), ("pattern", &pattern)] {
        let all = |n: usize| counted(|| load(&text(n))).1;
        let (few, many) = (all(500), all(4_000));
        // Eight times as many of both.
        assert!(many < 12 * few, "{what}: {few} and {many} bytes");
    }
}

/// A comparison of an argument with itself reads it once, in the certificate (rules.md §7.5) and in the meter.
#[test]
fn the_most_comparisons_of_one_number_are_within_the_meter() {
    // Six comparisons that read it, and 58 more: 64 steps for each character.
    let own = ["a == a", "a <= a", "a >= a", "a != a or 1 < 2", "a < a or 1 < 2", "a > a or 1 < 2"].join(", ");
    let schema = |n: usize| {
        let others = list(n, |i| format!("a > {i}"));
        format!("type T = closed < T Decimal > by \"x\" where T(a): {own}, {others} ok T(1) bad T(1)")
    };
    let longest = haus::parse_one(&format!("T(99.{})", "9".repeat(997))).unwrap();
    assert!(load(&schema(58)).decode("T", &longest).is_ok());
    assert_eq!(Schema::parse(&schema(59)).unwrap_err().code(), Some(Code::RuleTooLarge));
}

/// A `UInt64` has at most 20 digits: comparing it is one operation, whatever
/// it is compared with, so any number of rules around it may.
#[test]
fn comparing_a_uint64_in_many_rules_is_within_the_meter() {
    let conditions = list(30, |i| format!("n != {i}, n in 1..18446744073709551615"));
    // T30(T29(…T0(n)…)): each type's rule reads the one number.
    let around = |i: usize, n: &str| (0..=i).fold(n.to_owned(), |part, k| format!("T{k}({part})"));
    let types: String = (0..=30)
        .map(|i| {
            let part = if i == 0 { "UInt64".to_owned() } else { format!("T{}", i - 1) };
            let (binder, one) = (around(i, "n"), around(i, "1"));
            format!("type T{i} = closed < T{i} {part} > by \"t\" where {binder}: {conditions} ok {one} bad {one}\n")
        })
        .collect();
    let value = haus::parse_one(&around(30, "18446744073709551615")).unwrap();
    assert!(load(&types).decode("T30", &value).is_ok());
}

/// The `len` bounds of a clause are found once, not for each `is`.
#[test]
fn length_bounds_are_found_once() {
    let load = |n: usize| {
        let conditions = list(n, |i| format!("s is {{c{i}: \"\"}}, len(s) <= 1"));
        let text =
            format!("type T = closed < T String >\n by \"x\"\n where T(s): {conditions}\n ok T(\"\")\n bad T(\"a\")");
        time(|| assert_eq!(Schema::parse(&text).unwrap_err().code(), Some(Code::RuleTooLarge)))
    };
    let (few, many) = (load(1_000), load(16_000));
    assert!(many < 64 * few + Duration::from_millis(20), "{few:?}, and {many:?}");
    // The tightest one, of the capture that is the whole pattern; in a named pattern, too.
    let schema = Schema::parse(
        "pattern p = {a: \"x\"*} where len(a) <= 9, len(a) <= 7, len(a) <= 8\n\
         type T = closed < T String String String >\n by \"x\"\n where T(s, t, u): len(u) <= 1, s is {c: \"x\"*}, t is p,\n\
         len(c) <= 5, len(c) <= 3, len(c) <= 4, u is ({d: \"x\"*}), len(d) <= 2\n\
         ok T(\"\", \"\", \"\")\n bad T(\"xxxx\", \"\", \"\")",
    );
    let schema = schema.unwrap();
    let message = |text: &str| schema.decode("T", &haus::parse_one(text).unwrap()).unwrap_err().message;
    assert_eq!(message("T(\"xxxx\", \"\", \"\")"), "longer than 3 characters");
    assert_eq!(message("T(\"\", \"xxxxxxxx\", \"\")"), "longer than 7 characters");
    assert_eq!(message("T(\"\", \"\", \"xxx\")"), "a condition does not hold");
}

/// The messages of a named pattern's conditions are shared by its uses, in memory and in a program's bytes.
#[test]
fn messages_are_shared_by_the_uses_of_a_pattern() {
    let message = "\u{1F600}".repeat(512);
    let conditions = list(60, |i| format!("1 < {} otherwise \"{message}\"", i + 2));
    let uses: String = (0..400)
        .map(|i| format!("type T{i} = closed < T String > by \"x\" where T(s): s is p ok T(\"\") bad T(\"\")\n"))
        .collect();
    let text = format!("pattern p = \"a\" where {conditions}\n{uses}");
    let (schema, _, most) = counted(|| load(&text));
    assert!(most < 100 * text.len(), "{most} bytes for {}", text.len());
    let bytes = schema.files()[0].rules().unwrap().program.to_bytes();
    assert!(bytes.len() < 4 * text.len(), "{} bytes for {}", bytes.len(), text.len());
    let program = haus::rules::Program::from_bytes(&bytes).unwrap();
    assert_eq!(&program, &*schema.files()[0].rules().unwrap().program);
}

// ── limits ───────────────────────────────────────────────────

/// The text of `@deprecated` is shown whole, so it is short and can be (spec §14).
#[test]
fn the_text_of_deprecated_is_limited() {
    let schema = |text: &str| format!("type T = {{ a: Int, @deprecated(\"{text}\") b?: Int }}");
    let whole = "\u{1F600}".repeat(512);
    let e = load(&schema(&whole)).check_text("T", "{ a: 1, b: 2 }");
    assert!(e[0].message.contains(&whole), "{}", e[0].message);
    for text in [&*(whole + "x"), "a\\n", "a\\t", "a\\u{85}", "a\\u{202E}", "a\\u{2028}"] {
        let e = Schema::parse(&schema(text)).unwrap_err();
        assert_eq!((e.code(), e.position()), (Some(Code::AttributeArguments), Some((1, 20))), "{text}");
    }
    assert!(Schema::parse(&schema("\\u{e9}")).is_ok());
}

/// What an import names, and a file's path, are shown up to 256 characters (spec §9, item 2).
#[test]
fn paths_are_shown_up_to_256_characters() {
    let reason = |names: usize| {
        let module = format!("./{}x", "abcdefg/".repeat(names));
        let text = format!("import {module} (X)\ntype A = X");
        let sources = haus_schema::Sources::make("a.schema.haus", [("a.schema.haus", text)]).unwrap();
        (module, Schema::compile(&sources).unwrap_err().reason().to_owned())
    };
    let (module, short) = reason(30);
    assert!(short.contains(&module) && short.contains(&module[2..]) && !short.contains('…'), "{short}");
    let (_, long) = reason(4000);
    assert_eq!((long.matches('…').count(), long.chars().count() < 600), (2, true), "{long}");
}

/// A decoded value that is written longer than the text limit, and longer than it was read: an encoder
/// writes it with a larger limit only (spec §7.2).
#[test]
fn a_long_decoded_value_is_revealed() {
    let schema = load(
        "type Root = closed < A (Secret String) String >\ntype R = { k: Secret String, a: String }\ntype L = Array (Secret String)",
    );
    // A tab of a block string is two characters when it is written.
    let long = format!("\"\"\"\n{}\n\"\"\"", "\t".repeat(9_000_000));
    for (ty, text) in
        [("Root", format!("A(\"k\", {long})")), ("R", format!("{{ k: \"k\", a: {long} }}")), ("L", format!("[{long}]"))]
    {
        let value = haus::parse_one(&text).unwrap();
        let decoded = schema.decode(ty, &value).unwrap();
        assert!(decoded.has_secret());
        let written = |max_text_length| {
            let limits = Limits { max_text_length, ..Limits::default() };
            schema.encode_with(ty, &decoded, &EncodeOptions { reveal_secrets: true, limits })
        };
        assert_eq!(written(1 << 25).unwrap(), value);
        assert_eq!(written(1 << 24).unwrap_err().code, haus::ErrorCode::TextTooLong);
        assert_eq!(decoded.reveal(), value);
    }
}

/// A float is within the reader's limits as it is written in the input, however long the
/// one spelling is that it is decoded to; an encoder's limits hold for what it writes.
#[test]
fn check_and_decode_agree_on_number_limits() {
    let schema = load(
        "type F64 = Float64\ntype F32 = Float32\ntype D = Decimal\ntype I = Int\ntype A = Any\n\
         type Ruled = closed < R Float64 > by \"x\" where R(x): x > 0 ok R(1) bad R(0)",
    );
    let limits = Limits { max_number_length: 5, max_exponent: 10, ..Limits::default() };
    let options = CheckOptions { limits, ..CheckOptions::default() };
    let encode = EncodeOptions { limits, ..EncodeOptions::default() };
    for (ty, text, ok, written) in [
        ("F64", "1e20", true, false),
        ("F64", "1e-7", true, true),
        ("F64", "1e-5", true, false),
        ("F64", "0.1", true, true),
        ("F64", "1e10", true, false),
        ("F64", "123456", true, false),
        ("F32", "1e20", true, false),
        ("D", "1e10", true, true),
        ("D", "123456", false, false),
        ("I", "12345", true, true),
        ("I", "123456", true, false),
        ("A", "1e10", true, true),
        ("Ruled", "R(1e20)", true, false),
        ("Ruled", "R(-1e20)", false, false),
    ] {
        let value = haus::parse_one(text).unwrap();
        let decoded = schema.decode_with(ty, &value, &limits);
        assert_eq!(decoded.is_ok(), ok, "{ty} {text}: {decoded:?}");
        assert_eq!(schema.check_report(ty, std::slice::from_ref(&value), &options).ok(), ok, "{ty} {text}");
        if let Ok(decoded) = decoded {
            let encoded = schema.encode_with(ty, &decoded, &encode);
            assert_eq!(encoded.is_ok(), written, "{ty} {text}: {encoded:?}");
            assert!(encoded.is_ok() || encoded.is_err_and(|e: Issue| e.code == Code::NumberTooLong), "{ty} {text}");
        }
    }
}

// ── the stack ────────────────────────────────────────────────

/// Types of 128 levels, of every kind, are read, compiled, used and freed on
/// a stack of 512 KiB (spec §7.3; a debug build uses several times as much a level).
#[test]
fn the_deepest_types() {
    let deep = |open: &str, close: &str| format!("type T = {}Int{}", open.repeat(128), close.repeat(128));
    let types = [
        deep("(", ")"),
        deep("(Array ", ")"),
        deep("{ a?: ", " }"),
        deep("closed { @deprecated a?: ", ", b?: Int }"),
        deep("< A ", " >"),
        deep("closed < A Int ", " String | B >"),
        format!("type T a = {}a{}\ntype U = T Int", "< A { x: ".repeat(64), "} | ...E >".repeat(64))
            + "\ntype E = < Z >",
    ];
    on_a_stack_of(if cfg!(debug_assertions) { 2048 } else { 512 }, move || {
        for text in &types {
            let schema = load(text);
            assert_eq!(schema.warnings_left_out(), 0);
            assert!(!schema.has_secret("T"));
            let over = text.replacen("= ", "= (", 1) + ")";
            let e = Schema::parse(&over).err().and_then(|e| e.code());
            assert!(matches!(e, Some(Code::TypeTooDeep) | Some(Code::SchemaSyntax)), "{e:?}");
        }
    });
}

/// A chain of as many files as a schema may have, each imported by the one before.
#[test]
fn a_chain_of_imports_takes_no_stack() {
    let file = |i: usize| match i {
        255 => "type T255 = Int".to_owned(),
        _ => format!("import ./f{0} (T{0})\nimport std/uuid (Uuid)\ntype T{i} = {{ a?: T{0}, u?: Uuid }}", i + 1),
    };
    let files: Vec<(String, String)> = (0..255).map(|i| (format!("f{i}.schema.haus"), file(i))).collect();
    let with_last = |last: &str| {
        let files = files.iter().cloned().chain([("f255.schema.haus".to_owned(), last.to_owned())]);
        Sources::make(
            "f0.schema.haus",
            files.map(|(n, t)| (n, t.replace("import std/uuid (Uuid)\n", "").replace(", u?: Uuid", ""))),
        )
        .unwrap()
    };
    let (chain, cycle, broken) =
        (with_last(&file(255)), with_last("import ./f0 (T0)\ntype T255 = T0"), with_last("type T255 = Nope"));
    on_a_stack_of(if cfg!(debug_assertions) { 1024 } else { 256 }, move || {
        let schema = Schema::compile(&chain).unwrap();
        assert_eq!(schema.files().len(), 256);
        // The files in the order a walk down the imports meets them.
        assert!((0..256).all(|i| schema.files()[i].definitions()[0].name.as_ref() == format!("T{i}")));
        assert_eq!(Schema::compile(&cycle).unwrap_err().code(), Some(Code::ImportCycle));
        assert_eq!(Schema::compile(&broken).unwrap_err().code(), Some(Code::UnknownType));
    });
}
