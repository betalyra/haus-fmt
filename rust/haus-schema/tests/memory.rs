//! The memory that values and schemas take (spec §7, "Memory"), counted by an
//! allocator. It counts every thread's allocations, so the tests of this
//! binary run one after the other ([`alone`]), and no others are in it.

use haus_schema::{CheckOptions, Schema};
use std::alloc::{GlobalAlloc, Layout, System};
use std::fmt::Write as _;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{Mutex, MutexGuard, PoisonError};

/// The system's allocator, counting the bytes allocated now and the most at once.
struct Counting;

static NOW: AtomicUsize = AtomicUsize::new(0);
static MOST: AtomicUsize = AtomicUsize::new(0);

// SAFETY: every call goes to the system's allocator unchanged.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let now = NOW.fetch_add(layout.size(), Relaxed) + layout.size();
        MOST.fetch_max(now, Relaxed);
        // SAFETY: the caller's promises are passed on.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, at: *mut u8, layout: Layout) {
        NOW.fetch_sub(layout.size(), Relaxed);
        // SAFETY: the caller's promises are passed on.
        unsafe { System.dealloc(at, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

/// The most bytes allocated at once by `f`, beyond those before it.
fn most(f: impl FnOnce()) -> usize {
    let before = NOW.load(Relaxed);
    MOST.store(before, Relaxed);
    f();
    MOST.load(Relaxed) - before
}

/// Held by a test while it counts.
fn alone() -> MutexGuard<'static, ()> {
    static ONE: Mutex<()> = Mutex::new(());
    ONE.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Checking a file keeps no value it is done with: the most memory allocated
/// at once doesn't grow with their number.
#[test]
fn a_file_of_many_values_is_checked_without_keeping_them() {
    let _alone = alone();
    const FEW: usize = 100 * 1024;
    let schema = Schema::parse("type Many = Stream Int\ntype One = Int").unwrap();
    let options = CheckOptions::default();
    let good = "1,\n".repeat(100_000);
    // A syntax error at the end, and a byte that isn't UTF-8.
    let (broken, bytes) = (format!("{good}[1 2]"), [good.as_bytes(), b"\xFF"].concat());
    let check = |name: &str, text: &[u8]| {
        let mut found = vec![];
        let peak = most(|| {
            let report = schema.check_bytes_report(name, text, &options);
            found = report.issues.iter().map(|i| i.code.as_str()).collect();
        });
        (found, peak)
    };
    for (name, text, expected) in [
        ("Many", good.as_bytes(), vec![]),
        ("Many", broken.as_bytes(), vec!["missing-comma"]),
        ("One", good.as_bytes(), vec!["not-one-value"]),
        ("One", broken.as_bytes(), vec!["missing-comma"]),
    ] {
        let (found, peak) = check(name, text);
        assert_eq!(found, expected, "{name}");
        assert!(peak < FEW, "{name} {expected:?}: {peak} bytes at once for {} of text", text.len());
    }
    // A text that isn't UTF-8 is copied for its places (in a buffer that doubles), no more.
    let (found, peak) = check("Many", &bytes);
    assert_eq!(found, ["invalid-utf8"]);
    assert!(peak < 3 * bytes.len() + FEW, "{peak} bytes at once");
}

/// What `f` gives, the bytes it still holds, and the most allocated at once.
fn held<T>(f: impl FnOnce() -> T) -> (T, usize, usize) {
    let before = NOW.load(Relaxed);
    let mut result = None;
    let peak = most(|| result = Some(f()));
    (result.unwrap(), NOW.load(Relaxed) - before, peak)
}

/// `f` of each number below `n`, `by` between them.
fn rep(n: usize, by: &str, f: impl Fn(usize) -> String) -> String {
    (0..n).map(f).collect::<Vec<_>>().join(by)
}

/// Prints one measurement, and adds to `over` when it is over its limit.
fn judge(over: &mut String, what: &str, held: usize, peak: usize, size: usize, unit: &str, limit: f64) {
    let per = |bytes: usize| bytes as f64 / size as f64;
    println!("{what:<24} {:7.3} held, at most {limit}, {:7.3} at the peak, for each {unit}", per(held), per(peak));
    if per(held) > limit {
        writeln!(over, "{what}: {:.3} bytes held for each {unit}, at most {limit}", per(held)).unwrap();
    }
}

// The limits below are at most twice what was measured; those of load-ranges and
// load-calls, which hold next to nothing, some 400 KB in all. To measure again:
//
//   cargo test -p haus-fmt-schema --test memory -- --nocapture

/// Bytes held for each character of a text of 512 Ki characters by its value,
/// and by what decoding it gives (the value dropped); the text isn't counted.
/// The shapes are those of fuzz/src/plain/worst-cells.ts.
#[test]
fn values_hold_little_for_each_character() {
    const TEXT: usize = 1 << 19;
    let _alone = alone();
    let absent = format!("type Root = Array {{ {} }}", rep(1000, ", ", |i| format!("f{i}?: Int")));
    let operations = format!(
        "type T = closed < T Int32 >\n  by \"worst\"\n  where T(a): {}\n  ok T(1)\n  bad T(2000)\ntype Root = Array T",
        rep(48, ", ", |i| format!("a + {i} < 1000"))
    );
    let secrets = "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S";
    let string = format!("\"{}\"", "a".repeat(TEXT - 16));
    // The name, the schema, the piece repeated in an array, and the two limits.
    let cells = [
        ("ints", "type Root = Array Int", "1", 40.0, 40.0),
        ("any", "type Root = Array Any", "1", 40.0, 40.0),
        ("records", "type Root = Array { a: Int }", "{a:1}", 40.0, 40.0),
        ("absent", &absent, "{}", 30.0, 30.0),
        ("variants", "type Root = Array < A | B >", "A", 40.0, 40.0),
        ("strings", "type Root = Array String", "\"a\"", 20.0, 20.0),
        ("string", "type Root = Array String", &string, 2.0, 2.0),
        ("secrets", secrets, "1", 40.0, 50.0),
        ("operations", &operations, "T(1)", 40.0, 40.0),
    ];
    let mut over = String::new();
    for (name, schema, piece, parsed, decoded) in cells {
        let schema = Schema::parse(schema).unwrap();
        let text = format!("[{}]", format!("{piece},").repeat((TEXT - 2) / (piece.len() + 1)));
        let (value, bytes, peak) = held(|| haus::parse_one(&text).unwrap());
        judge(&mut over, &format!("{name}, parsed"), bytes, peak, text.len(), "character", parsed);
        drop(value);
        let (_root, bytes, peak) = held(|| schema.decode("Root", &haus::parse_one(&text).unwrap()).unwrap());
        judge(&mut over, &format!("{name}, decoded"), bytes, peak, text.len(), "character", decoded);
    }
    assert!(over.is_empty(), "\n{over}");
}

/// Bytes held by a loaded schema for each point of its load cost (spec §14),
/// at about a quarter of the budget. The shapes are those of fuzz/src/plain/worst-cells.ts.
#[test]
fn schemas_hold_little_for_each_point_of_their_cost() {
    let _alone = alone();
    let spreads = format!(
        "type R0 = {{ f0: Int }}\n{}type Root = R509",
        rep(509, "", |i| format!("type R{} = {{ ...R{i}, f{}: Int }}\n", i + 1, i + 1))
    );
    let instances = format!(
        "type G a = {{ {} }}\n{}type Root = {{ {} }}",
        rep(500, ", ", |i| format!("f{i}: a")),
        rep(125, "", |i| format!("type A{i} = {{ x{i}: Int }}\ntype U{i} = G A{i}\n")),
        rep(125, ", ", |i| format!("u{i}: U{i}"))
    );
    let letter = |code: usize| char::from_u32(code as u32).unwrap();
    let ranges = format!(
        "chars c = {}\n{}type Root = Int",
        rep(9000, " | ", |i| format!("\"{}\"", letter(0x4e00 + 2 * i))),
        rep(15, "", |k| {
            let wide = rep(30, " ", |i| format!("\"{}\"..\"{}\"", letter(0x3000 + i), letter(0x9fff0 + i)));
            format!("pattern p{k} = {wide} c\n")
        })
    );
    let calls = format!(
        "fn f(x) = x{}\nfn pick(a, b) = a\ntype Root = closed < T String >\n  by \"worst\"\n  \
         where T(s): pick(len(s), {}) < 9\n  ok T(\"a\")\n  bad T(\"{}\")",
        " + 1".repeat(50),
        rep(1000, " + ", |i| format!("f({i})")),
        "a".repeat(20)
    );
    let cells = [
        ("load-spreads", spreads, 4.0),
        ("load-instances", instances, 2.0),
        ("load-ranges", ranges, 0.1),
        ("load-calls", calls, 0.1),
    ];
    let mut over = String::new();
    for (name, text, limit) in cells {
        let (schema, bytes, peak) = held(|| Schema::parse(&text).unwrap());
        let cost = schema.load_cost().total() as usize;
        judge(&mut over, name, bytes, peak, cost, "point of load cost", limit);
    }
    assert!(over.is_empty(), "\n{over}");
}
