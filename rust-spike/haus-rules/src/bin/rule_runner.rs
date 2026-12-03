//! The differential rule fuzz runner (draft 3, "Differential rule fuzz: batch format").
//!
//!   rule_runner DIR N
//!
//! For each k in 0…N−1 (five digits, 00000): DIR/k.rules is a rules file and
//! DIR/k.cases has one line `TYPE HEX` or `@TYPE HEX` per test (spec/rules.md,
//! Appendix A). Output, in order: `k load ok`
//! or `k load err CODE`; after `load ok`, per case `k i ok` or `k i no HEX`
//! (the message as hex of its UTF-8 bytes). Exit status 0 unless the input
//! can't be read.

use std::fmt::Write as _;
use std::io::Write as _;
use std::path::Path;

use haus_rules::Rules;

fn hex(s: &str) -> String {
    s.bytes().fold(String::with_capacity(2 * s.len()), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

fn unhex(h: &str) -> Option<Vec<u8>> {
    let bs = h.as_bytes();
    if !bs.len().is_multiple_of(2) {
        return None;
    }
    let digit = |c: u8| (c as char).to_digit(16);
    bs.chunks(2).map(|p| Some((digit(p[0])? * 16 + digit(p[1])?) as u8)).collect()
}

/// One case line's result: `ok`, `no HEX`, or `err bad-hex` / `err invalid-utf8`.
///
/// The line is split at its spaces: the first field is `TYPE`, the second `HEX`
/// (empty when missing), and further fields are ignored. `TYPE` tests the value
/// `TYPE(s)`; `@TYPE` the value without payload whose tag is `s`.
fn case(rules: &Rules, line: &str) -> String {
    let mut fields = line.split(' ');
    let ty = fields.next().unwrap_or_default();
    let h = fields.next().unwrap_or_default();
    match unhex(h).map(String::from_utf8) {
        Some(Ok(text)) => {
            let result = match ty.strip_prefix('@') {
                Some(ty) => rules.check_tag(ty, &text),
                None => rules.check(ty, &text),
            };
            match result {
                Ok(()) => "ok".to_string(),
                Err(r) => format!("no {}", hex(&r.message)),
            }
        }
        Some(Err(_)) => "err invalid-utf8".to_string(),
        None => "err bad-hex".to_string(),
    }
}

/// The output lines for one rules file and its cases.
fn run_one(k: &str, src: &str, cases: &str) -> String {
    let mut out = String::new();
    match Rules::compile(src) {
        Err(e) => {
            let _ = writeln!(out, "{k} load err {}", e.code.name());
        }
        Ok(rules) => {
            let _ = writeln!(out, "{k} load ok");
            let counted = cases.lines().filter(|l| !l.bytes().all(|b| b.is_ascii_whitespace()));
            for (i, line) in counted.enumerate() {
                let _ = writeln!(out, "{k} {i} {}", case(&rules, line));
            }
        }
    }
    out
}

/// Runs every file in turn, printing each one's lines as soon as they are known.
fn run(dir: &Path, n: usize) -> Result<(), String> {
    let read = |name: String| std::fs::read_to_string(dir.join(&name)).map_err(|e| format!("{name}: {e}"));
    (0..n).try_for_each(|k| {
        let k = format!("{k:05}");
        let (src, cases) = (read(format!("{k}.rules"))?, read(format!("{k}.cases"))?);
        // A panic is a bug of this implementation: nothing for this file, the
        // panic on stderr (the default hook prints it), and on to the next file.
        // RULE_RUNNER_PANIC_ON=k makes file k panic: a test of this recovery.
        let planted = std::env::var("RULE_RUNNER_PANIC_ON").is_ok_and(|p| p == k);
        match std::panic::catch_unwind(
            || if planted { panic!("planted panic in {k}") } else { run_one(&k, &src, &cases) },
        ) {
            Ok(lines) => emit(&lines),
            Err(_) => eprintln!("rule_runner: {k}: panicked, no output for this file"),
        }
        Ok(())
    })
}

/// Writes to standard output; a reader that closed it early ends the run quietly.
fn emit(text: &str) {
    let mut out = std::io::stdout().lock();
    if let Err(e) = out.write_all(text.as_bytes()).and_then(|()| out.flush()) {
        if e.kind() != std::io::ErrorKind::BrokenPipe {
            eprintln!("rule_runner: {e}");
            std::process::exit(1);
        }
        std::process::exit(0);
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (dir, n) = match args.as_slice() {
        [dir, n] => match n.parse::<usize>() {
            Ok(n) => (dir.clone(), n),
            Err(_) => usage(),
        },
        _ => usage(),
    };
    // Compiling recurses over nesting (at most 128 levels, through at most 128
    // named patterns or calls): a large stack keeps hostile rules from crashing it.
    let worker = std::thread::Builder::new().stack_size(256 << 20).spawn(move || run(Path::new(&dir), n));
    match worker.expect("spawn the worker").join().expect("the worker ran") {
        Ok(()) => {}
        Err(e) => {
            eprintln!("rule_runner: {e}");
            std::process::exit(1);
        }
    }
}

fn usage() -> ! {
    eprintln!("usage: rule_runner DIR N");
    std::process::exit(2);
}
