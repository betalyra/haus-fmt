//! The batch runner of the rule language (test-suite/rules/formats.md, Appendix A), on
//! haus-fmt-schema's rules: the conformance suite (test-suite/rules) and the
//! differential rule fuzzer (fuzz/README.md, "Rules") run it.
//!
//!   cargo build --release -p haus-fmt-schema --example rule_runner
//!   target/release/examples/rule_runner DIR N
//!
//! For each k in 0…N−1 (five digits, 00000): DIR/k.rules is a schema file
//! with rules, DIR/k.cases has one line per test: `TYPE HEX`, `@TYPE HEX` or
//! `=TYPE HEX`. The output, on standard output, is the format's
//! ([`haus_schema::rulelang::batch::run`]). Exit status 0 unless the input
//! can't be read.
//!
//!   target/release/examples/rule_runner --time RULES FILE
//!
//! The std/time fuzzer's mode (fuzz/README.md, "std/time"): `ok` or `no` for each line
//! `TYPE HEX` of FILE, by the rules of RULES
//! (test-suite/rules/schemas/std-time.schema.haus).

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

/// The std/time fuzzer's mode (fuzz/README.md, "std/time"): for each line `TYPE HEX`
/// of FILE (a text as hex of its UTF-8 bytes), `ok` or `no` by the rule of
/// TYPE in the rules file RULES, as `haus-ref --time-batch` answers.
fn time(rules: &Path, file: &Path) -> Result<(), String> {
    let src = std::fs::read_to_string(rules).map_err(|e| format!("{}: {e}", rules.display()))?;
    let rules = batch::load(&src).map_err(|(code, message)| format!("{}: {message}", code.as_str()))?;
    let input = std::fs::read_to_string(file).map_err(|e| format!("{}: {e}", file.display()))?;
    let line = |l: &str| {
        let Some((ty, h)) = l.split_once(' ') else { return "err bad line".to_owned() };
        let text = (0..h.len())
            .step_by(2)
            .map(|i| h.get(i..i + 2).and_then(|d| u8::from_str_radix(d, 16).ok()))
            .collect::<Option<Vec<u8>>>()
            .filter(|_| h.len() % 2 == 0)
            .map(String::from_utf8);
        match text.map(|t| t.map(|t| rules.check(ty, &t))) {
            Some(Ok(Some(Ok(())))) => "ok".to_owned(),
            Some(Ok(Some(Err(_)))) => "no".to_owned(),
            Some(Ok(None)) => format!("err unknown type {ty}"),
            Some(Err(_)) => "err invalid UTF-8".to_owned(),
            None => "err bad hex".to_owned(),
        }
    };
    emit(&input.lines().filter(|l| !l.is_empty()).map(|l| line(l) + "\n").collect::<String>());
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let done = match args.as_slice() {
        [flag, rules, file] if flag == "--time" => time(Path::new(rules), Path::new(file)),
        [dir, n] => match n.parse::<usize>() {
            Ok(n) => run(Path::new(dir), n),
            Err(_) => usage(),
        },
        _ => usage(),
    };
    if let Err(e) = done {
        eprintln!("rule_runner: {e}");
        std::process::exit(1);
    }
}

fn usage() -> ! {
    eprintln!("usage: rule_runner DIR N | rule_runner --time RULES FILE");
    std::process::exit(2);
}
