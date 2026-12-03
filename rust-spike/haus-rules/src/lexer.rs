//! Tokens of a rules file: the comments, blanks and quoted strings of a schema file.

use crate::ast::Line;
use crate::{Code, Error};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Tok {
    Str(String),
    Num(u64),
    /// Any other number literal (`1.5`, `1e3`, `0x1F`, `1_000`, one beyond `u64`):
    /// valid only in an example value.
    OtherNum(String),
    /// `[a-z_][A-Za-z0-9_]*`: names and the words of the language.
    Low(String),
    /// `[A-Z][A-Za-z0-9_]*`: type names and tags.
    Up(String),
    /// The module after `import` (grammar.ebnf `module`): `std/time`, `@a/b@1`, `./common`.
    Module(String),
    Sym(&'static str),
    Eof,
}

#[derive(Clone, Debug)]
pub struct Token {
    pub tok: Tok,
    pub line: Line,
    /// A blank or comment comes right before it (`p*n..m` and `"a".."f"` allow none inside).
    pub spaced: bool,
}

const SYMBOLS: [&str; 24] = [
    "...", "..", "??", "<=", ">=", "==", "!=", "(", ")", "{", "}", "<", ">", "=", ",", ":", "|", "?", "*", "+", "-",
    "[", "]", "@",
];

pub fn lex(src: &str) -> Result<Vec<Token>, Error> {
    let cs: Vec<char> = src.chars().collect();
    let (mut i, mut line, mut out) = (0, 1, Vec::new());
    let mut spaced = true;
    // The token after the word `import` may be a module, which has characters of its own.
    let mut module_next = false;
    while i < cs.len() {
        let c = cs[i];
        let err = |m: &str| Error::new(Code::Syntax, line, m);
        let before = out.len();
        if let Some(m) = module_next.then(|| module(&cs, i)).flatten() {
            let (text, next) = m.map_err(|m| err(&m))?;
            out.push(Token { tok: Tok::Module(text), line, spaced });
            i = next;
        } else if c == '\n' {
            line += 1;
            i += 1;
        } else if c == ' ' || c == '\t' || (c == '\r' && cs.get(i + 1) == Some(&'\n')) {
            i += 1;
        } else if c == '/' && cs.get(i + 1) == Some(&'/') {
            while i < cs.len() && cs[i] != '\n' {
                i += 1;
            }
        } else if c == '/' && cs.get(i + 1) == Some(&'*') {
            let start = line;
            i = block_comment(&cs, i, &mut line)
                .ok_or_else(|| Error::new(Code::Syntax, start, "unterminated comment"))?;
        } else if c == '"' {
            let (s, next) = string(&cs, i + 1).map_err(|m| err(&m))?;
            out.push(Token { tok: Tok::Str(s), line, spaced });
            i = next;
        } else if c.is_ascii_digit() {
            let start = i;
            i = number_end(&cs, i);
            let text: String = cs[start..i].iter().collect();
            // A leading zero (`007`) keeps its text, so a value can refuse it.
            let tok = match text.parse() {
                Ok(n) if !(text.len() > 1 && text.starts_with('0')) => Tok::Num(n),
                _ => Tok::OtherNum(text),
            };
            out.push(Token { tok, line, spaced });
        } else if c.is_ascii_alphabetic() || c == '_' {
            let start = i;
            while i < cs.len() && (cs[i].is_ascii_alphanumeric() || cs[i] == '_') {
                i += 1;
            }
            let word: String = cs[start..i].iter().collect();
            let tok = if c.is_ascii_uppercase() { Tok::Up(word) } else { Tok::Low(word) };
            out.push(Token { tok, line, spaced });
        } else {
            let sym = SYMBOLS
                .iter()
                .find(|s| s.chars().enumerate().all(|(k, sc)| cs.get(i + k) == Some(&sc)))
                .ok_or_else(|| err(&format!("unexpected character {c:?}")))?;
            out.push(Token { tok: Tok::Sym(sym), line, spaced });
            i += sym.chars().count();
        }
        spaced = out.len() == before;
        if !spaced {
            module_next = matches!(&out[before].tok, Tok::Low(w) if w == "import");
        }
    }
    out.push(Token { tok: Tok::Eof, line, spaced });
    Ok(out)
}

/// A module (grammar.ebnf `module`) starting at `i`: its text and the index after it,
/// or None where no module starts (the parser reports what stands there instead).
///
/// `std/` and a name; `@` and everything up to a blank or `(` (a package, checked
/// when it is resolved, never here); a path, whose names are checked here. A module
/// that starts with `.` but not with `./` or `../` is a schema binding's
/// `unknown-module`, also not checked here.
fn module(cs: &[char], i: usize) -> Option<Result<(String, usize), String>> {
    let text = |end: usize| cs[i..end].iter().collect::<String>();
    let run = |from: usize, ok: fn(char) -> bool| (from..cs.len()).find(|&k| !ok(cs[k])).unwrap_or(cs.len());
    if cs[i..].starts_with(&['s', 't', 'd', '/']) {
        let end = run(i + 4, |c| c.is_ascii_alphanumeric() || c == '_');
        let name_ok = cs.get(i + 4).is_some_and(|c| c.is_ascii_lowercase() || *c == '_');
        return Some(if name_ok { Ok((text(end), end)) } else { Err("expected a module name after std/".into()) });
    }
    match cs[i] {
        '@' => {
            let end = run(i + 1, |c| !matches!(c, ' ' | '\t' | '\n' | '\r' | '('));
            Some(Ok((text(end), end)))
        }
        '.' => {
            let end = run(i, |c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '/' | '-'));
            let path = text(end);
            Some(if valid_path(&path) { Ok((path, end)) } else { Err(format!("{path} is not a path")) })
        }
        _ => None,
    }
}

/// grammar.ebnf `path` for a module that starts with `./` or `../`; any other
/// text that starts with `.`, but `.` alone, passes (unknown-module, not syntax).
fn valid_path(path: &str) -> bool {
    let names = if let Some(rest) = path.strip_prefix("./") {
        rest
    } else if path.starts_with("../") {
        path.trim_start_matches("../")
    } else {
        return path != ".";
    };
    let name = |n: &str| {
        n.chars().next().is_some_and(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
            && n.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-'))
    };
    names.split('/').all(name)
}

/// The end of a number literal starting at `i`: digits with `_`, `0x`/`0b`
/// prefixes, a fraction (`.` and a digit, so `1..9` stays a range) and an exponent.
fn number_end(cs: &[char], mut i: usize) -> usize {
    let at = |k: usize| cs.get(k).copied().unwrap_or(' ');
    let run = |mut k: usize, ok: fn(char) -> bool| {
        while ok(at(k)) || (at(k) == '_' && ok(at(k + 1))) {
            k += 1;
        }
        k
    };
    // A prefix only with a digit of its base after it: `0bad` is `0` and `bad`
    // (no blank is needed before a keyword).
    if at(i) == '0' && at(i + 1) == 'x' && at(i + 2).is_ascii_hexdigit() {
        return run(i + 2, |c| c.is_ascii_hexdigit());
    }
    if at(i) == '0' && at(i + 1) == 'b' && matches!(at(i + 2), '0' | '1') {
        return run(i + 2, |c| c == '0' || c == '1');
    }
    i = run(i, |c| c.is_ascii_digit());
    if at(i) == '.' && at(i + 1).is_ascii_digit() {
        i = run(i + 1, |c| c.is_ascii_digit());
    }
    let sign = usize::from(matches!(at(i + 1), '+' | '-'));
    if matches!(at(i), 'e' | 'E') && at(i + 1 + sign).is_ascii_digit() {
        i = run(i + 1 + sign, |c| c.is_ascii_digit());
    }
    i
}

/// Skips a nested block comment starting at `i`; the index after it.
fn block_comment(cs: &[char], mut i: usize, line: &mut Line) -> Option<usize> {
    let mut depth = 0;
    while i < cs.len() {
        match (cs[i], cs.get(i + 1)) {
            ('/', Some('*')) => (depth, i) = (depth + 1, i + 2),
            ('*', Some('/')) => {
                (depth, i) = (depth - 1, i + 2);
                if depth == 0 {
                    return Some(i);
                }
            }
            ('\n', _) => (*line, i) = (*line + 1, i + 1),
            _ => i += 1,
        }
    }
    None
}

/// A basic string's value, from after its opening quote; the index after the closing one.
fn string(cs: &[char], mut i: usize) -> Result<(String, usize), String> {
    let mut s = String::new();
    loop {
        match cs.get(i) {
            None | Some('\n') => return Err("unterminated string".into()),
            Some('"') => return Ok((s, i + 1)),
            Some('\\') => {
                let (c, next) = escape(cs, i + 1)?;
                s.push(c);
                i = next;
            }
            Some(&c) if (c as u32) < 0x20 || (0x7f..=0x9f).contains(&(c as u32)) => {
                return Err("control character in a string".into());
            }
            Some(&c) => {
                s.push(c);
                i += 1;
            }
        }
    }
}

fn escape(cs: &[char], i: usize) -> Result<(char, usize), String> {
    let simple = |c| Ok((c, i + 1));
    match cs.get(i) {
        Some('"') => simple('"'),
        Some('\\') => simple('\\'),
        Some('n') => simple('\n'),
        Some('r') => simple('\r'),
        Some('t') => simple('\t'),
        Some('u') if cs.get(i + 1) == Some(&'{') => {
            let end = (i + 2..cs.len()).find(|&k| cs[k] == '}').ok_or("bad escape")?;
            let hex: String = cs[i + 2..end].iter().collect();
            let ok_len = (1..=6).contains(&hex.len());
            let c = u32::from_str_radix(&hex, 16).ok().filter(|_| ok_len).and_then(char::from_u32);
            c.map(|c| (c, end + 1)).ok_or_else(|| "bad escape".into())
        }
        _ => Err("bad escape".into()),
    }
}
