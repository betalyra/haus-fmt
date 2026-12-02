//! Tokens of a rules file: the comments, blanks and quoted strings of a schema file.

use crate::ast::Line;
use crate::{Code, Error};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Tok {
    Str(String),
    Num(u64),
    /// `[a-z_][A-Za-z0-9_]*`: names and the words of the language.
    Low(String),
    /// `[A-Z][A-Za-z0-9_]*`: type names and tags.
    Up(String),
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
    while i < cs.len() {
        let c = cs[i];
        let err = |m: &str| Error::new(Code::Syntax, line, m);
        let before = out.len();
        if c == '\n' {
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
            while i < cs.len() && cs[i].is_ascii_digit() {
                i += 1;
            }
            let text: String = cs[start..i].iter().collect();
            let n = text.parse().map_err(|_| err("number too large"))?;
            out.push(Token { tok: Tok::Num(n), line, spaced });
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
    }
    out.push(Token { tok: Tok::Eof, line, spaced });
    Ok(out)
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
