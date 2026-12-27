//! Packages' rules (packages.md §4, §6) and packages and files as values
//! (§2, §3): a package's rules are written in its `schema.haus`, in the
//! rule language, and every compile loads them and checks them, always;
//! a manifest with the field `rules` of packages.md 0.2 is
//! `package-manifest` where a schema reaches it. Decoding, checking and
//! encoding check the rules on the values the schema decoded. And the
//! standard module std/uuid, loaded from its text.

use haus::ErrorCode;
use haus_schema::{Decoded, EncodeOptions, Package, Schema, Sources};

/// `@acme/codes`: `Code` has a rule, three capital letters.
const CODES: &str = "type Code = < >\n  by \"three capital letters\"\n  where tag is upper*3 otherwise \"not three \
                     capital letters\"\n  ok EUR\n  bad Eur\ntype Label = String";

fn codes() -> Package {
    Package::make(r#"{ name: "@acme/codes", version: "1.0.0" }"#, CODES).unwrap()
}

/// The schema `text` (the file `app.schema.haus`), compiled with `packages`.
fn compile(text: &str, packages: impl IntoIterator<Item = Package>) -> Result<Schema, haus_schema::Error> {
    let sources = Sources::make("app.schema.haus", [("app.schema.haus", text)])?.with_packages(packages)?;
    Schema::compile(&sources)
}

const APP: &str = "import @acme/codes@1 (Code)\ntype Root = { code: Code }";

#[test]
fn decoding_checks_a_packages_rule_on_the_value_decoded() {
    let text = "import @acme/codes@1 (Code)\ntype Root = { code: Code, key?: Secret Code }";
    let schema = compile(text, [codes()]).unwrap();
    let decode = |text: &str| schema.decode("Root", &haus::parse_one(text).unwrap());
    assert!(decode("{ code: EUR }").is_ok());
    // rule-rejected, with the type's id; the message is the rule's.
    let e = decode("{ code: Eur }").unwrap_err();
    assert_eq!((e.code, e.path_string()), (ErrorCode::RuleRejected, "$.code".to_owned()));
    assert_eq!(e.message, "not three capital letters");
    assert_eq!(e.rejection().map(|r| r.type_id()), Some("@acme/codes@1#Code"));
    let json = e.to_json();
    assert!(json.contains(r#""type":"@acme/codes@1#Code","docs""#) && !json.contains("\"rule\""), "{json}");
    // Inside a secret: at the secret, without the value or the type.
    let e = decode("{ code: EUR, key: Eur }").unwrap_err();
    assert_eq!((e.code, e.path_string()), (ErrorCode::InvalidSecret, "$.key".to_owned()));
    assert!(!e.message.contains("Eur"));
    assert!(e.rejection().is_none() && !e.to_json().contains("@acme"), "{}", e.to_json());
    // The checker reports it too, at its place.
    let issues = schema.check_text("Root", "{ code: Usd }");
    assert_eq!(issues.iter().map(|i| i.code).collect::<Vec<_>>(), [ErrorCode::RuleRejected]);
    assert_eq!(issues[0].rejection().map(|r| r.type_id()), Some("@acme/codes@1#Code"));
    // Encoding a value the rule rejects: cannot-encode, which names the type in its message.
    let wrong = haus_schema::Decoded::Value(haus::parse_one("{ code: Eur }").unwrap());
    let e = schema.encode("Root", &wrong).unwrap_err();
    assert_eq!((e.code, e.path_string()), (ErrorCode::CannotEncode, "$.code".to_owned()));
    assert_eq!(e.message, "not three capital letters (the rule of @acme/codes@1#Code)");
    assert!(e.rejection().is_none());
}

#[test]
fn checking_hands_a_rule_the_value_decoded_as_decoding_does() {
    let nums = "type Ratio = closed < Ratio Float64 >\n  by \"t\"\n  where Ratio(r): r == 2 otherwise \"not 2\"\n  \
                ok Ratio(2)\n  bad Ratio(3)\ntype Count = closed < Count Int >\n  by \"t\"\n  where Count(n): n == 0 \
                otherwise \"not Count(0)\"\n  ok Count(0)\n  bad Count(1)";
    let nums = Package::make(r#"{ name: "@acme/nums", version: "1.0.0" }"#, nums).unwrap();
    let text = "import @acme/nums@1 (Ratio, Count)\ntype Root = { r: Ratio, c: Count }";
    let schema = compile(text, [nums]).unwrap();
    // Written otherwise than decoded: `2.00` is the Float64 2, `-0` and `0x0` the Int 0.
    for data in
        ["{ r: Ratio(2.00), c: Count(-0) }", "{ r: Ratio(20e-1), c: Count(0x0) }", "{ r: Ratio(2), c: Count(0) }"]
    {
        assert!(schema.decode("Root", &haus::parse_one(data).unwrap()).is_ok(), "decoding {data}");
        let issues = schema.check_text("Root", data);
        assert!(issues.is_empty(), "checking {data}: {issues:?}");
        let report = schema.check_report("Root", &haus::parse(data).unwrap(), &Default::default());
        assert!(report.ok(), "checking {data} as values: {:?}", report.issues);
    }
    // Rejected alike, with the same error at the same place.
    let data = "{ r: Ratio(2.50), c: Count(-0) }";
    let e = schema.decode("Root", &haus::parse_one(data).unwrap()).unwrap_err();
    let issues = schema.check_text("Root", data);
    assert_eq!(issues.len(), 1, "{issues:?}");
    assert_eq!((issues[0].code, &issues[0].message, issues[0].path_string()), (e.code, &e.message, e.path_string()));
    assert_eq!(e.message, "not 2");
    assert_eq!(issues[0].rejection().map(|r| r.type_id()), Some("@acme/nums@1#Ratio"));
}

#[test]
fn encoding_refuses_what_a_rule_rejects_and_secrets() {
    let text = "import @acme/codes@1 (Code)\ntype Root = { code: Code, key?: Secret String }";
    let schema = compile(text, [codes()]).unwrap();
    let decoded = schema.decode("Root", &haus::parse_one("{ code: EUR, key: \"sk\" }").unwrap()).unwrap();
    let e = schema.encode("Root", &decoded).unwrap_err();
    assert_eq!((e.code, e.path_string()), (ErrorCode::CannotEncode, "$.key".to_owned()));
    let reveal = haus_schema::EncodeOptions { reveal_secrets: true, ..Default::default() };
    let value = schema.encode_with("Root", &decoded, &reveal).unwrap();
    assert_eq!(haus::canonical(&value), r#"{code:EUR,key:"sk"}"#);
}

#[test]
fn a_rule_of_a_package_that_doesnt_load_fails_the_compile_at_the_import() {
    let broken = "type Code = closed < Code String >\n  by \"t\"\n  where Code(s): len(s) * len(s) > 0 otherwise \"m\"\n  \
                  ok Code(\"a\")\n  bad Code(\"\")";
    let broken = Package::make(r#"{ name: "@acme/codes", version: "1.0.0" }"#, broken).unwrap();
    let e = compile(APP, [broken]).unwrap_err();
    assert_eq!((e.code(), e.position()), (Some(ErrorCode::RuleInvalid), Some((1, 1))), "{e}");
    assert!(e.reason().contains("@acme/codes"), "{e}");
}

#[test]
fn a_manifest_with_the_rules_field_is_package_manifest_where_it_is_reached() {
    for rules in [r#"{ "Code": "iso" }"#, "{}", r#""iso""#] {
        let manifest = format!("{{ name: \"@acme/codes\", version: \"1.0.0\", rules: {rules} }}");
        let package = Package::make(&manifest, CODES).unwrap();
        let e = compile(APP, [package]).unwrap_err();
        assert_eq!(e.code(), Some(ErrorCode::PackageManifest), "{rules}: {e}");
        assert!(e.reason().contains("@acme/codes") && e.reason().contains("rules"), "{e}");
    }
    // A package no import reaches is not checked.
    let other = Package::make(r#"{ name: "@acme/other", version: "1.0.0", rules: 1 }"#, "type X = Int").unwrap();
    assert!(compile("type Root = Int", [other]).is_ok());
}

#[test]
fn packages_given_as_values_have_one_name_each() {
    let changed = Package::make(r#"{ name: "@acme/codes", version: "1.0.0" }"#, "type Code = String").unwrap();
    let sources = Sources::make("app.schema.haus", [("app.schema.haus", APP)]).unwrap().with_package(codes());
    let e = sources.unwrap().with_package(changed).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::DuplicatePackage));
    // A copy is one package.
    assert!(compile(APP, [codes(), codes()]).is_ok());
}

#[test]
fn files_made_from_data_import_each_other_inside_the_root() {
    let make = |files: &[(&str, &str)]| Sources::make("app.schema.haus", files.iter().copied());
    let sources = make(&[
        ("app.schema.haus", "import ./sub/common (Id)\ntype Root = { id: Id }"),
        ("sub/common.schema.haus", "import ../more (N)\ntype Id = N"),
        ("more.schema.haus", "type N = Int"),
    ])
    .unwrap();
    let schema = Schema::compile(&sources).unwrap();
    assert!(schema.decode("Root", &haus::parse_one("{ id: 1 }").unwrap()).is_ok());
    let e = Schema::compile(&make(&[("app.schema.haus", "import ../up (X)\ntype R = X")]).unwrap()).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::ImportOutsideRoot));
    let e = Schema::compile(&make(&[("app.schema.haus", "import ./gone (X)\ntype R = X")]).unwrap()).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::ImportNotFound));
    assert_eq!(make(&[("other.schema.haus", "")]).unwrap_err().code(), Some(ErrorCode::ImportNotFound));
}

#[test]
fn std_uuid_is_a_standard_module_with_its_rule() {
    let schema = Schema::parse("import std/uuid (Uuid)\ntype Root = { id: Uuid }").unwrap();
    let decode = |text: &str| schema.decode("Root", &haus::parse_one(text).unwrap());
    assert!(decode(r#"{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }"#).is_ok());
    let e = decode(r#"{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }"#).unwrap_err();
    assert_eq!((e.code, e.path_string()), (ErrorCode::RuleRejected, "$.id".to_owned()));
    assert_eq!(e.rejection().map(|r| r.type_id()), Some("std/uuid#Uuid"));
    // Its shape is its schema's: `closed < Uuid String >`.
    assert_eq!(decode(r#"{ id: Guid("x") }"#).unwrap_err().code, ErrorCode::UnknownTag);
    // A schema from text is ./schema (spec §13.3, packages.identity.text-schema).
    assert_eq!(schema.definition("Root").map(|d| &*d.id), Some("./schema#Root"));
    let file = schema.files().iter().find(|f| f.id.as_deref() == Some("std/uuid")).expect("std/uuid is loaded");
    assert!(file.is_standard() && file.path.is_none());
    let e = Schema::parse("import std/uuid (Guid)\ntype R = Guid").unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::UnknownImport));
    let e = Schema::parse("import std/geo (LatLng)\ntype R = LatLng").unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::UnknownModule));
    assert!(e.reason().contains("std/time and std/uuid"), "{e}");
}

/// spec §13.2, prelude.std.uuid-moved: the former package @haus-fmt/uuid.
#[test]
fn an_import_of_the_former_uuid_package_points_to_std_uuid() {
    let e = compile("import @haus-fmt/uuid@1 (Uuid)\ntype R = Uuid", []).unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::ImportNotFound), "{e}");
    assert!(e.reason().contains("std/uuid"), "{e}");
    assert!(e.hint().contains("import std/uuid (Uuid)"), "{}", e.hint());
    // Other packages that nothing gives: no word of it.
    let e = compile("import @acme/ids@1 (Id)\ntype R = Id", []).unwrap_err();
    assert!(!e.reason().contains("std/uuid"), "{e}");
}

/// Writing a field that a closed record doesn't list is `unknown-field`, as
/// reading it is (spec §15, "Encoding").
#[test]
fn a_field_a_closed_record_does_not_list_is_not_written() {
    let schema = Schema::parse(
        "type Base = { id: Int }\n\
         type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }\n\
         type V = < K closed { a: Int } | O { a: Int } >\n\
         type O = { id: Int }",
    )
    .unwrap();
    let reveal = EncodeOptions { reveal_secrets: true, ..EncodeOptions::default() };
    for (ty, value, want) in [
        ("C", "{ id: 1, extra: 2 }", Some((ErrorCode::UnknownField, "$.extra"))),
        ("C", "{ id: 1, inner: { a: 1, extra: 2 } }", Some((ErrorCode::UnknownField, "$.inner.extra"))),
        ("V", "K { a: 1, extra: 2 }", Some((ErrorCode::UnknownField, "$.extra"))),
        ("C", "{ id: 1, k: { a: 1, hunter2: 2 } }", Some((ErrorCode::InvalidSecret, "$.k"))),
        ("V", "O { a: 1, extra: 2 }", None),
        ("O", "{ id: 1, extra: 2 }", None),
    ] {
        let value = Decoded::Value(haus::parse_one(value).unwrap());
        let e = schema.encode_with(ty, &value, &reveal).err();
        assert!(!format!("{e:?}").contains("hunter2"), "{e:?}");
        let got = e.map(|e| (e.code, e.path_string()));
        assert_eq!(got, want.map(|(code, path)| (code, path.to_owned())), "{value}");
    }
}

/// A schema's text given in code has the limit of a file (spec §13.3).
#[test]
fn a_schema_text_has_at_most_1_mib() {
    let text = |bytes: usize| format!("type A = Int //{}", "x".repeat(bytes - 15));
    assert!(Schema::parse(&text(1 << 20)).is_ok());
    for bytes in [(1 << 20) + 1, (16 << 20) + 1] {
        assert_eq!(Schema::parse(&text(bytes)).unwrap_err().code(), Some(ErrorCode::FileTooLarge));
        assert_eq!(haus_schema::syntax::parse(&text(bytes)).unwrap_err().code, ErrorCode::FileTooLarge);
    }
}
