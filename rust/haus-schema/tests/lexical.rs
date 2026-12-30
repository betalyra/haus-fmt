//! A schema file's blanks, strings and nesting are checked in the tokens its
//! parser reads, whatever they are (spec §14; rules.md §3.2, §7.6): `"""` is
//! `""` and another string in a rule, which need a blank between them, and
//! opens a block string in an example.

use haus_schema::syntax;

fn code(text: &str) -> Option<&'static str> {
    syntax::parse(text).err().map(|e| e.code.as_str())
}

/// Two quotes and a third are never a block string in a rule: `""` directly
/// followed by another string is a syntax error there. With a blank between
/// them, what follows is read as what it is: a type nested too deep, and the
/// characters core §4 forbids.
#[test]
fn a_triple_quote_in_a_rule_hides_nothing() {
    let deep = format!("{}Int{}", "(".repeat(4000), ")".repeat(4000));
    for quotes in ["\"\"\"\"", "\"\"\"a\"", "(\"\"\"a\") \"\""] {
        assert_eq!(code(&format!("pattern p = {quotes}\ntype X = {deep}")), Some("schema-syntax"), "{quotes}");
    }
    for quotes in ["\"\" \"\"", "\"\"/**/\"a\"", "(\"\" \"a\") \"\" \"\""] {
        assert_eq!(code(&format!("pattern p = {quotes}\ntype X = Int")), None, "{quotes}");
        assert_eq!(code(&format!("pattern p = {quotes}\ntype X = {deep}")), Some("type-too-deep"), "{quotes}");
        for (raw, want) in [("\u{202E}", "bidi-control"), ("\u{1}", "control-character")] {
            assert_eq!(code(&format!("pattern p = {quotes}\n// {raw}\ntype X = Int")), Some(want), "{quotes}");
        }
    }
    // In an example it does open a block string, whose mistakes are those of data.
    let rule = |example: &str| {
        format!("type T = closed < T String >\n by \"x\"\n where T(s): len(s) > 0\n ok T({example})\n bad T(\"\")")
    };
    assert_eq!(code(&rule("\"\"\"\n  a\n  \"\"\"")), None);
    assert_eq!(code(&rule("\"\"\"\n  \u{202E}\n  \"\"\"")), Some("bidi-control"));
    assert_eq!(code(&rule("\"\"\"\n  a")), Some("unterminated-block-string"));
    assert_eq!(code(&rule("\"a\\q\"")), Some("invalid-escape"));
    assert_eq!(code(&rule("007")), Some("schema-syntax"));
}

/// A text that ends in the middle of an escape.
#[test]
fn a_backslash_at_the_end_is_an_error() {
    for text in ["type A = { \"a\\", "pattern p = \"a\\", "@a(\"x\\", "type T = < T >\n by \"x\"\n ok T(\"a\\"] {
        let code = code(text);
        assert!(matches!(code, Some("unterminated-string" | "invalid-escape")), "{text}: {code:?}");
    }
}

/// After any tokens the parser accepts, in every part of a file, what
/// follows is read as what it is: a type a level too deep, and a comment
/// with a character that may not stand in it, are errors.
#[test]
fn whatever_is_accepted_was_checked() {
    let tokens = [
        "\"",
        "\"\"",
        "\"\"\"",
        "\"\"\"\"",
        "\"a\"",
        "\"\\\"\"",
        "\"\"\"\n\"\"\"",
        "\\",
        "(",
        ")",
        "{",
        "}",
        "[",
        "]",
        "|",
        ",",
        "*",
        "?",
        "+",
        "..",
        "@",
        "@a(",
        "//",
        "//\"\n",
        "/*",
        "*/",
        "/*\"*/",
        "\n",
        " ",
        "x",
        "x ",
        "T",
        "T(",
        "1",
        "len(s)",
        "{c: \"a\"}",
        "s is ",
        "digit",
        ">",
        "<",
        "==",
        "ok ",
        "bad ",
        "where ",
        ":",
        "type A = Int\n",
        "...B",
    ];
    // Parts of a file, a token soup in the middle.
    let parts = [
        ("pattern p = ", ""),
        ("pattern p = \"a\" where ", ""),
        ("chars c = ", ""),
        ("fn f(x) = ", ""),
        ("type T = < T String >\n by ", "\n ok T(\"\")\n bad T(\"a\")"),
        ("type T = < T String >\n by \"x\"\n where T(s): ", "\n ok T(\"\")\n bad T(\"a\")"),
        ("type T = < T String >\n by \"x\"\n where tag is ", "\n ok T(\"\")\n bad T(\"a\")"),
        ("type T = < T String >\n by \"x\"\n ok ", ""),
        ("type T = < T String >\n by \"x\"\n ok T(", ")\n bad T(\"a\")"),
        ("@a(", ") type T = Int"),
        ("@", " type T = Int"),
        ("type R = { ", ": Int }"),
        ("type R = < ", " >"),
        ("type R = ", ""),
    ];
    let mut state = 0x9E37_79B9_7F4A_7C15u64;
    let mut random = |n: usize| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state % n as u64) as usize
    };
    let deep = format!("{}Int{}", "(".repeat(129), ")".repeat(129));
    let mut accepted = vec![0; parts.len()];
    for i in 0..300_000 {
        let (before, after) = parts[i % parts.len()];
        let soup: String = (0..1 + random(5)).map(|_| tokens[random(tokens.len())]).collect();
        let text = format!("{before}{soup}{after}\n");
        if code(&format!("{text}type Z = Int")).is_some() {
            continue;
        }
        accepted[i % parts.len()] += 1;
        assert_eq!(code(&format!("{text}type Z = {deep}")), Some("type-too-deep"), "{text}");
        assert_eq!(code(&format!("{text}type Z = /*\u{202E}*/ Int")), Some("bidi-control"), "{text}");
        assert_eq!(code(&format!("{text}type Z = {{ \"\u{1}\": Int }}")), Some("control-character"), "{text}");
    }
    assert!(accepted.iter().all(|&n| n > 50), "{accepted:?}");
}

/// An example that is no haus value is `schema-syntax`; the mistakes in its
/// comments, whitespace and strings, and what is beyond a limit of data,
/// keep their codes (spec/rules.md §8.1).
#[test]
fn an_example_keeps_the_codes_of_its_text_and_limits() {
    let digits = format!("A(1{})", "0".repeat(1000));
    let deep = format!("A({}{})", "[".repeat(256), "]".repeat(256));
    let cases = [
        ("T(abc)", "schema-syntax"),
        ("T(007)", "schema-syntax"),
        ("T(x\"0\")", "schema-syntax"),
        ("T(\"a\",,)", "schema-syntax"),
        ("{ a: 1, a: 2 }", "schema-syntax"),
        ("T(/ 1)", "stray-slash"),
        ("T(/* 1)", "unterminated-comment"),
        ("T(1\r2)", "lone-carriage-return"),
        ("T(\"a\nb\")", "string-line-break"),
        ("T(\"a)", "unterminated-string"),
        ("T(\"\\q\")", "invalid-escape"),
        ("T(\"\\u{D800}\")", "invalid-unicode-escape"),
        ("T(\"\t\")", "control-character"),
        ("T(\"\u{202e}\")", "bidi-control"),
        ("T(\"\"\"a\"\"\")", "block-string-opening"),
        ("T(\"\"\"\n a", "unterminated-block-string"),
        ("A(1e6145)", "exponent-too-large"),
        (&digits, "number-too-long"),
        (&deep, "nesting-too-deep"),
    ];
    for (example, code) in cases {
        let text = format!(
            "type T = closed < T String | A Int >\n  by \"t\"\n  where T(s): s is \"a\"\n  ok T(\"a\")\n  bad {example}"
        );
        let e = haus_schema::Schema::parse(&text).expect_err(example);
        assert_eq!(e.code().map(|c| c.as_str()), Some(code), "{example:.40}: {e}");
        assert!(e.position().is_some_and(|(line, _)| line == 5), "{example:.40}: {e}");
    }
}
