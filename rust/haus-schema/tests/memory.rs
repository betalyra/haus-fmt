//! Checking a file keeps no value it is done with (spec §7, "Memory"): the
//! most memory allocated at once while a file of many values is checked
//! doesn't grow with their number. The one test of this binary, since the
//! allocator counts every thread's allocations.

use haus_schema::{CheckOptions, Schema};
use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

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

#[test]
fn a_file_of_many_values_is_checked_without_keeping_them() {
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
