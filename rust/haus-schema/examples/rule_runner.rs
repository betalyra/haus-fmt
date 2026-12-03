//! The batch runner of the rule language (spec/rules.md, Appendix A), on
//! haus-fmt-schema's rules: the conformance suite (test-suite/rules) and the
//! differential rule fuzzer (fuzz/src/rule-diff.ts) run it.
//!
//!   cargo build --release -p haus-fmt-schema --example rule_runner
//!   rule_runner DIR N
//!
//! For each k in 0…N−1 (five digits, 00000): DIR/k.rules is a schema file
//! with rules, DIR/k.cases has one line per test: `TYPE HEX` (the value
//! `TYPE(s)`, checked by the type's rule only), `@TYPE HEX` (the value
//! without payload whose tag is `s`, checked by the type's tag clause only),
//! or `=TYPE HEX` (haus text, a whole value decoded as `TYPE` by the schema
//! decoder: its shape, the rules of its parts, then its own rule). Output, in
//! order: `k load ok` or `k load err CODE`; after `load ok`, per counted line
//! `k i ok`, `k i no HEX`, `k i at PATH HEX` or `k i err CODE`, messages as
//! hex of their UTF-8 bytes. Exit status 0 unless the input can't be read.

use haus_schema::Schema;
use haus_schema::rulelang::batch::{self, BatchRules};
use std::fmt::Write as _;
use std::io::Write as _;
use std::path::Path;

fn hex(s: &str) -> String {
    s.bytes().fold(String::with_capacity(2 * s.len()), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

/// Lowercase hex only (Appendix A): an odd length or another character is no hex.
fn unhex(h: &str) -> Option<Vec<u8>> {
    let digit = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    };
    let bs = h.as_bytes();
    if !bs.len().is_multiple_of(2) {
        return None;
    }
    bs.chunks(2).map(|p| Some(digit(p[0])? * 16 + digit(p[1])?)).collect()
}

const NOT_A_TYPE: &str = "not a type of these rules";

/// The file's schema, for `=TYPE` lines: loaded once, when the first one comes.
struct Whole<'t> {
    text: &'t str,
    schema: Option<Result<Schema, String>>,
}

impl Whole<'_> {
    fn decode(&mut self, ty: &str, text: &str) -> String {
        let text_ref = self.text;
        let schema = self.schema.get_or_insert_with(|| {
            Schema::parse(text_ref).map_err(|e| e.code().map_or("schema-syntax", |c| c.as_str()).to_owned())
        });
        let schema = match schema {
            Ok(s) => s,
            Err(code) => return format!("err {code}"),
        };
        let value = match haus::parse_one(text) {
            Ok(v) => v,
            Err(e) => return format!("err {}", e.code.as_str()),
        };
        match schema.decode(ty, &value) {
            Ok(_) => "ok".to_owned(),
            Err(e) if e.code == haus::ErrorCode::RuleRejected => match e.path_string().as_str() {
                "$" => format!("no {}", hex(&e.message)),
                path => format!("at {path} {}", hex(&e.message)),
            },
            Err(e) => format!("err {}", e.code.as_str()),
        }
    }
}

/// One case line's result.
fn case(rules: &BatchRules, whole: &mut Whole, line: &str) -> String {
    let mut fields = line.split(' ');
    let ty = fields.next().unwrap_or_default();
    let h = fields.next().unwrap_or_default();
    let text = match unhex(h).map(String::from_utf8) {
        Some(Ok(text)) => text,
        Some(Err(_)) => return "err invalid-utf8".to_owned(),
        None => return "err bad-hex".to_owned(),
    };
    let verdict = |r: Option<Result<(), String>>| match r {
        None => format!("no {}", hex(NOT_A_TYPE)),
        Some(Ok(())) => "ok".to_owned(),
        Some(Err(message)) => format!("no {}", hex(&message)),
    };
    if let Some(ty) = ty.strip_prefix('@') {
        return verdict(rules.check_tag(ty, &text));
    }
    if let Some(ty) = ty.strip_prefix('=') {
        return match rules.compiled().rule_of(ty) {
            Err(()) => format!("no {}", hex(NOT_A_TYPE)),
            Ok(_) => whole.decode(ty, &text),
        };
    }
    verdict(rules.check(ty, &text))
}

/// The output lines for one rules file and its cases.
fn run_one(k: &str, src: &[u8], cases: &str) -> String {
    let mut out = String::new();
    let Ok(text) = std::str::from_utf8(src) else {
        let _ = writeln!(out, "{k} load err invalid-utf8");
        return out;
    };
    match batch::load(text) {
        Err((code, _)) => {
            let _ = writeln!(out, "{k} load err {}", code.as_str());
        }
        Ok(rules) => {
            let _ = writeln!(out, "{k} load ok");
            let mut whole = Whole { text, schema: None };
            let counted = cases.lines().filter(|l| !l.bytes().all(|b| b.is_ascii_whitespace()));
            for (i, line) in counted.enumerate() {
                let _ = writeln!(out, "{k} {i} {}", case(&rules, &mut whole, line));
            }
        }
    }
    out
}

/// Runs every file in turn, printing each one's lines as soon as they are known.
fn run(dir: &Path, n: usize) -> Result<(), String> {
    (0..n).try_for_each(|k| {
        let k = format!("{k:05}");
        let rules = std::fs::read(dir.join(format!("{k}.rules"))).map_err(|e| format!("{k}.rules: {e}"))?;
        let cases = std::fs::read_to_string(dir.join(format!("{k}.cases"))).map_err(|e| format!("{k}.cases: {e}"))?;
        // A panic is a bug: nothing for this file, the panic on stderr, and on to the next.
        match std::panic::catch_unwind(|| run_one(&k, &rules, &cases)) {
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
