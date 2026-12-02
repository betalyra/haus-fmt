//! The fuzzer's runner (fuzz/src/time.ts): for each line `TYPE HEX` of FILE
//! (the text as hex-encoded UTF-8), `ok` or `no`, as `haus-ref --time-batch`.
//!
//!   time-runner [--rules RULES] FILE      (default: rust-spike/time.rules, built in)

use haus_rules::Rules;

const TIME_RULES: &str = include_str!("../../../time.rules");

fn unhex(hex: &str) -> Option<Vec<u8>> {
    let digit = |c: u8| (c as char).to_digit(16);
    let bs = hex.as_bytes();
    if !bs.len().is_multiple_of(2) {
        return None;
    }
    bs.chunks(2).map(|p| Some((digit(p[0])? * 16 + digit(p[1])?) as u8)).collect()
}

fn line(rules: &Rules, l: &str) -> String {
    let Some((ty, hex)) = l.split_once(' ') else { return "err bad line".into() };
    if !rules.has_type(ty) {
        return format!("err unknown type {ty}");
    }
    match unhex(hex).map(String::from_utf8) {
        Some(Ok(text)) if rules.check(ty, &text).is_ok() => "ok".into(),
        Some(Ok(_)) => "no".into(),
        Some(Err(_)) => "err invalid UTF-8".into(),
        None => "err bad hex".into(),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (src, file) = match args.as_slice() {
        [flag, rules, file] if flag == "--rules" => (std::fs::read_to_string(rules).expect("read the rules"), file),
        [file] => (TIME_RULES.to_string(), file),
        _ => {
            eprintln!("usage: time-runner [--rules RULES] FILE");
            std::process::exit(2);
        }
    };
    let rules = Rules::compile(&src).unwrap_or_else(|e| {
        eprintln!("{e}");
        std::process::exit(1);
    });
    let input = std::fs::read_to_string(file).expect("read the cases");
    let out: String = input.lines().filter(|l| !l.is_empty()).map(|l| line(&rules, l) + "\n").collect();
    print!("{out}");
}
