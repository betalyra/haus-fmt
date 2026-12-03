//! The batch runner of the rule language (spec/rules.md, Appendix A), on
//! haus-fmt-schema's rules: the conformance suite (test-suite/rules) and the
//! differential rule fuzzer (fuzz/src/rule-diff.ts) run it.
//!
//!   cargo build --release -p haus-fmt-schema --example rule_runner
//!   target/release/examples/rule_runner DIR N
//!
//! For each k in 0…N−1 (five digits, 00000): DIR/k.rules is a schema file
//! with rules, DIR/k.cases has one line per test: `TYPE HEX`, `@TYPE HEX` or
//! `=TYPE HEX`. The output, on standard output, is the format's
//! ([`haus_schema::rulelang::batch::run`]). Exit status 0 unless the input
//! can't be read.

use haus_schema::rulelang::batch;
use std::io::Write as _;
use std::path::Path;

/// Runs every file in turn, printing each one's lines as soon as they are known.
fn run(dir: &Path, n: usize) -> Result<(), String> {
    (0..n).try_for_each(|k| {
        let k = format!("{k:05}");
        let rules = std::fs::read(dir.join(format!("{k}.rules"))).map_err(|e| format!("{k}.rules: {e}"))?;
        let cases = std::fs::read_to_string(dir.join(format!("{k}.cases"))).map_err(|e| format!("{k}.cases: {e}"))?;
        // A panic is a bug: nothing for this file, the panic on stderr, and on to the next.
        match std::panic::catch_unwind(|| batch::run(&k, &rules, &cases)) {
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
    if let Err(e) = run(Path::new(&dir), n) {
        eprintln!("rule_runner: {e}");
        std::process::exit(1);
    }
}

fn usage() -> ! {
    eprintln!("usage: rule_runner DIR N");
    std::process::exit(2);
}
