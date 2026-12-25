//! What loading a schema points out (spec §14, "A warning about a schema file").

use haus_schema::{MAX_WARNINGS, Schema, Sources};

fn load(text: &str) -> Schema {
    Schema::parse(text).unwrap_or_else(|e| panic!("{e}"))
}

/// Each warning's place and code.
fn warnings(text: &str) -> Vec<String> {
    let schema = load(text);
    let shown = |w: &haus_schema::Warning| {
        let (line, column) = w.position().expect("a place");
        format!("{line}:{column} {}", w.code().expect("a code").as_str())
    };
    schema.warnings().iter().map(shown).collect()
}

const PORT: &str = "type Port = closed < Port Int32 >\n  by \"TCP\"\n  where Port(n): n in 1..65535\n  \
                    ok Port(1)\n  bad Port(0)\n";

#[test]
fn a_spread_that_drops_a_rule() {
    // At the name after `...`, also through an alias, once for each spread.
    let text = format!("{PORT}type A = Port\ntype E = closed < ...Port | Socket String >\ntype F = < X | ...A >");
    assert_eq!(warnings(&text), ["7:22 spread-drops-rule", "8:19 spread-drops-rule"]);
    // The case in a payload keeps it, and so do the payloads of cases copied.
    let kept = format!("{PORT}type E = closed < Tcp Port | Socket String >\ntype F = < ...E >");
    assert_eq!(warnings(&kept), [] as [&str; 0]);
}

#[test]
fn types_without_a_value() {
    let cases: &[(&str, &[&str])] = &[
        ("type A = { a: A }", &["1:6 uninhabited-type"]),
        ("type A = { a?: A }\ntype B = { a: Maybe B }\ntype C = { a: Array C }", &[]),
        // Two that need each other, each once.
        ("type C = closed < X C | Y D >\ntype D = { c: C }", &["1:6 uninhabited-type", "2:6 uninhabited-type"]),
        // An open variant has the values of other tags; one that is empty may be meant.
        ("type O = < X O >", &[]),
        ("type F = < >\ntype E = closed < ...F >\ntype G = { e: E }", &[]),
        // A generic type through its instances, at its definition, once.
        (
            "type I a = { x: a, y: I a }\ntype J = I Int\ntype K = I Bool",
            &["1:6 uninhabited-type", "2:6 uninhabited-type", "3:6 uninhabited-type"],
        ),
        ("type I a = { x: a, y: I a }", &[]),
        // Through a Secret, a result, and a record case.
        ("type U = { v: Secret U }", &["1:6 uninhabited-type"]),
        ("type U = Result U U", &["1:6 uninhabited-type"]),
        ("type U = closed < A { u: U } | B Int U >", &["1:6 uninhabited-type"]),
    ];
    for (text, want) in cases {
        assert_eq!(&warnings(text), want, "{text}");
    }
}

#[test]
fn attributes_and_deprecated_types() {
    let text = "@since(1) @since type A = { @new x: Int }\n@deprecated(\"use A\") type B = Int\n\
                type C = { b: B, c: Array B }\n@deprecated type D = { b: B }\ntype E = { ...D }";
    assert_eq!(
        warnings(text),
        [
            "1:1 unknown-attribute",
            "1:11 unknown-attribute",
            "1:29 unknown-attribute",
            "3:15 deprecated",
            "3:27 deprecated",
            "5:15 deprecated",
        ]
    );
    // Of an imported file, too; what is wrong in that file is its own.
    let sources = Sources::make(
        "a.schema.haus",
        [
            ("a.schema.haus", "import ./b (B)\ntype A = { b: B }"),
            ("b.schema.haus", "@deprecated type B = Int\ntype C = { c: C }"),
        ],
    );
    let schema = Schema::compile(&sources.unwrap()).unwrap();
    let shown: Vec<String> = schema.warnings().iter().map(ToString::to_string).collect();
    assert_eq!(shown, ["2:15: B is deprecated"]);
    assert_eq!(schema.files()[1].warnings().len(), 1);
}

#[test]
fn cases_without_a_json_form() {
    // At the tag, by name and through a spread of fields; a copied case where it is written.
    let text = "type R = { \"_tag\": Int }\ntype Q = { ...R }\ntype V = < A { \"_args\": Int } | B Q | C R R >\n\
                type W = < ...V >";
    assert_eq!(warnings(text), ["3:12 no-json-form", "3:33 no-json-form"]);
}

#[test]
fn warnings_are_capped_for_a_schema() {
    let many = |n: usize, name: &str| -> String { (0..n).map(|i| format!("@x type {name}{i} = Int\n")).collect() };
    let schema = load(&many(MAX_WARNINGS + 50, "A"));
    assert_eq!((schema.warnings().len(), schema.warnings_left_out()), (MAX_WARNINGS, 50));
    let sources = Sources::make(
        "a.schema.haus",
        [("a.schema.haus", format!("import ./b (B0)\n{}", many(150, "A"))), ("b.schema.haus", many(150, "B"))],
    );
    let schema = Schema::compile(&sources.unwrap()).unwrap();
    let counts: Vec<usize> = schema.files().iter().map(|f| f.warnings().len()).collect();
    assert_eq!((counts, schema.warnings_left_out()), (vec![150, 50], 100));
}
