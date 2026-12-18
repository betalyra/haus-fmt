//! Types with rules nested in types with rules, nested deep (deep.schema.haus,
//! and forest.schema.haus with a package's, packages/forest; see build.rs).
//! A rule is checked on the value the schema decoded, which decoding builds
//! from its parts' values as it goes: each value is decoded, read from JSON
//! and written once, not once more for each rule around it (spec §7,
//! `limits.work.proportional`). With a codec inside, the results and the
//! errors are those without it, as haus-fmt-schema's decoder gives them.

mod deep {
    haus::include_schema!("deep");
}
mod deep_coded {
    haus::include_schema!("deep_coded");
}
mod deep_by_hand {
    haus::include_schema!("deep_by_hand");
}
mod forest {
    haus::include_schema!("forest");
}
mod forest_coded {
    haus::include_schema!("forest_coded");
}

use haus::{Decode, Decoder, Encode, Encoder, ErrorCode as Code, FromJson, Limits, ToJson, Value};
use haus_schema::{Package, Schema, Sources};
use std::cell::Cell;

thread_local! {
    /// How many values the codecs below encoded on this thread.
    static ENCODED: Cell<usize> = const { Cell::new(0) };
}

/// The values the codecs encoded since the last call.
fn encoded() -> usize {
    ENCODED.with(|n| n.replace(0))
}

/// A codec for Int64 that counts the values it encodes, and rejects 7.
pub struct Counted;

impl haus::Codec for Counted {
    const ID: &'static str = "prelude#Int64";
    type Base = i64;
    type Target = i64;
    type Error = String;
    fn decode(n: i64) -> Result<i64, String> {
        if n == 7 { Err("seven".into()) } else { Ok(n) }
    }
    fn encode(n: &i64) -> i64 {
        ENCODED.with(|c| c.set(c.get() + 1));
        *n
    }
}

/// A codec for the forest package's Price that counts the values it encodes, and rejects 7.
pub struct CountedPrice;

impl haus::Codec for CountedPrice {
    const ID: &'static str = haus_test_forest::Price::ID;
    type Base = haus_test_forest::Price;
    type Target = i64;
    type Error = String;
    fn decode(haus_test_forest::Price(n): haus_test_forest::Price) -> Result<i64, String> {
        if n == 7 { Err("seven".into()) } else { Ok(n) }
    }
    fn encode(n: &i64) -> haus_test_forest::Price {
        ENCODED.with(|c| c.set(c.get() + 1));
        haus_test_forest::Price(*n)
    }
}

/// An Int64 with hand-written `Decode`, `Encode`, `FromJson` and `ToJson`,
/// which give no value the schema decoded (`decode_with_value`'s default),
/// and count the values encoded.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Hand(i64);

impl Decode for Hand {
    fn decode_with(v: &Value, d: Decoder) -> Result<Hand, haus::DecodeError> {
        i64::decode_with(v, d).map(Hand)
    }
}

impl Encode for Hand {
    fn encode_with(&self, e: Encoder) -> Result<Value, haus::EncodeError> {
        ENCODED.with(|c| c.set(c.get() + 1));
        self.0.encode_with(e)
    }
}

impl FromJson for Hand {
    fn from_json_with(json: &haus::Json, d: Decoder) -> Result<Hand, haus::DecodeError> {
        i64::from_json_with(json, d).map(Hand)
    }
}

impl ToJson for Hand {
    fn to_json_with(&self, e: Encoder) -> Result<haus::Json, haus::EncodeError> {
        self.0.to_json_with(e)
    }
}

/// A codec for Int64 whose base is [`Hand`].
pub struct ByHand;

impl haus::Codec for ByHand {
    const ID: &'static str = "prelude#Int64";
    type Base = Hand;
    type Target = i64;
    type Error = std::convert::Infallible;
    fn decode(Hand(n): Hand) -> Result<i64, std::convert::Infallible> {
        Ok(n)
    }
    fn encode(n: &i64) -> Hand {
        Hand(*n)
    }
}

/// Deep enough for the chains below: a node is two levels (its payload and its array).
fn limits() -> Limits {
    Limits { max_depth: 256, ..Limits::default() }
}

/// Nodes around nodes, `numbers[0]` the outermost, the innermost around `width` leaves `Node(2, [])`.
fn chain(tag: &str, numbers: &[i64], width: usize) -> String {
    let leaf = |n: i64| format!("{tag}({}, [])", price(tag, n));
    let leaves = vec![leaf(2); width].join(", ");
    numbers.iter().rev().fold(leaves, |inner, &n| format!("{tag}({}, [{inner}])", price(tag, n)))
}

/// A node's number: a `Price` in a `Tree`.
fn price(tag: &str, n: i64) -> String {
    if tag == "Tree" { format!("Price({n})") } else { n.to_string() }
}

fn parse(text: &str) -> Value {
    haus::parse_one_with(text, &limits()).expect("parses")
}

fn decode<T: Decode>(v: &Value) -> Result<T, haus::DecodeError> {
    T::decode_with(v, Decoder::new(&limits()))
}

fn read<T: FromJson>(json: &haus::Json) -> Result<T, haus::DecodeError> {
    T::from_json_with(json, Decoder::new(&limits()))
}

const DEPTH: usize = 100;
const WIDTH: usize = 50;

#[test]
fn rules_nested_deep_are_checked_without_encoding_again() {
    let v = parse(&chain("Node", &[0; DEPTH], WIDTH));
    let numbers = DEPTH + WIDTH;
    encoded();
    let node: deep_coded::Node = decode(&v).expect("decodes");
    // A rule sees the values the schema decoded: the codec's are not encoded back to check it.
    assert_eq!(encoded(), 0, "decoding");
    let json = node.to_json_with(Encoder::new(&limits())).expect("written");
    // Checking the rules encodes the value once, then it is written.
    assert_eq!(encoded(), 2 * numbers, "writing JSON");
    let again: deep_coded::Node = read(&json).expect("read");
    assert_eq!(encoded(), 0, "reading JSON");
    assert_eq!(again, node);
    let value = node.encode_with(Encoder::new(&limits())).expect("encoded");
    assert_eq!(encoded(), numbers, "encoding");
    // The same value as without the codec.
    let plain: deep::Node = decode(&v).expect("decodes");
    assert_eq!(plain.encode_with(Encoder::new(&limits())).expect("encoded"), value);
}

#[test]
fn a_part_with_a_hand_written_decode_is_encoded_alone() {
    // A codec's base with a hand-written `Decode` gives no value: the value
    // of that part alone is encoded, once, not the values around it at
    // every rule around them.
    let v = parse(&chain("Node", &[0; DEPTH], WIDTH));
    let numbers = DEPTH + WIDTH;
    encoded();
    let node: deep_by_hand::Node = decode(&v).expect("decodes");
    assert_eq!(encoded(), numbers, "decoding");
    let json = node.to_json_with(Encoder::new(&limits())).expect("written");
    encoded();
    let again: deep_by_hand::Node = read(&json).expect("read");
    assert_eq!(encoded(), numbers, "reading JSON");
    assert_eq!(again, node);
    // The same value, and the same errors, as without the codec.
    let plain: deep::Node = decode(&v).expect("decodes");
    let value = |e| node.encode_with(e).expect("encoded");
    assert_eq!(plain.encode_with(Encoder::new(&limits())).expect("encoded"), value(Encoder::new(&limits())));
    let bad = chain("Node", &(0..DEPTH as i64).map(|i| if i == 60 { -1 } else { 0 }).collect::<Vec<_>>(), 3);
    same_error::<deep_by_hand::Node, deep::Node>(&bad, None);
}

#[test]
fn the_value_a_rule_sees_is_what_the_value_encodes_to() {
    let texts = [
        "Tree(0, Leaf)",
        "Tree(1, Fork { kids: {}, next: None, nodes: [] })",
        // Keys out of order, optional fields, a secret, `Maybe`, an unknown tag, numbers written two ways.
        r#"Tree(-0, Fork {
            nodes: [Node(0x10, [Node(2, [])])],
            next: Some(Tree(3, Other(1, "x"))),
            kids: { b: Tree(4, Leaf), a: Tree(5, Fork { note: "n", pin: 1234, kids: {}, next: None, nodes: [] }) },
            pin: 9,
        })"#,
    ];
    let reveal = Encoder::new(&limits()).reveal_secrets();
    for text in texts {
        let v = parse(text);
        let d = Decoder::new(&limits());
        let (tree, value) = deep::Tree::decode_with_value(&v, d).expect(text);
        let encoded = tree.encode_with(reveal).expect(text);
        assert_eq!(value.as_ref(), Some(&encoded), "{text}");
        let json = tree.to_json_with(reveal).expect(text);
        let (again, value) = deep::Tree::from_json_with_value(&json, d).expect(text);
        assert_eq!((again, value), (tree, Some(encoded)), "{text}");
    }
    // The application's copy of a package's type, with a codec inside: the
    // value the package's type decodes to, which the codec doesn't change.
    let v = parse(&format!("{{ trees: [{}] }}", chain("Tree", &[3; 10], 4)));
    let d = Decoder::new(&limits());
    let (_, value) = forest_coded::Forest::decode_with_value(&v, d).expect("decodes");
    let package = forest::Forest::decode_with(&v, d).expect("decodes");
    assert_eq!(value, Some(package.encode_with(reveal).expect("encoded")));
}

/// The first error decoding `text` (haus, or schema-based JSON if `json`)
/// as `T`, and as `U`, the same type without a codec: the same.
fn same_error<T: Decode + FromJson, U: Decode + FromJson + ToJson>(
    text: &str,
    json: Option<&str>,
) -> haus::DecodeError {
    let (with, without) = match json {
        None => {
            let v = parse(text);
            (decode::<T>(&v).map(drop), decode::<U>(&v).map(drop))
        }
        Some(json) => {
            let json = haus::json::parse_with(json, &limits()).expect("JSON");
            (read::<T>(&json).map(drop), read::<U>(&json).map(drop))
        }
    };
    let (with, without) = (with.expect_err(text), without.expect_err(text));
    assert_eq!(with, without, "{text}");
    with
}

/// The JSON of `text` with its 5s made -1s: a value the rules reject, which can't be written.
fn json_of<T: Decode + ToJson>(text: &str) -> String {
    let x: T = decode(&parse(text)).expect(text);
    let json = haus::json::write_with(&x.to_json_with(Encoder::new(&limits())).expect(text), &limits());
    json.expect(text).replace("\"5\"", "\"-1\"")
}

/// The first error haus-fmt-schema's decoder gives for `text` with the type `ty` of `schema`.
fn checked(schema: &Schema, ty: &str, text: &str) -> (Code, String) {
    let issue = schema.decode_with(ty, &parse(text), &limits()).expect_err(text);
    (issue.code, issue.path_string())
}

#[test]
fn a_rule_failing_deep_inside_is_the_same_error_with_and_without_a_codec() {
    let sources = Sources::make("deep.schema.haus", [("deep.schema.haus", include_str!("../deep.schema.haus"))]);
    let schema = Schema::compile(&sources.expect("sources")).expect("compiles");
    for at in [0, 1, DEPTH / 2, DEPTH - 1] {
        let bad = |n: i64| (0..DEPTH).map(|i| if i == at { n } else { 0 }).collect::<Vec<_>>();
        let text = chain("Node", &bad(-1), 3);
        let e = same_error::<deep_coded::Node, deep::Node>(&text, None);
        assert_eq!((e.code, e.reason.as_str()), (Code::RuleRejected, "negative"));
        let place = format!("${}", "[1][0]".repeat(at));
        assert_eq!(e.place(), place);
        assert_eq!(checked(&schema, "Node", &text), (e.code, place));
        // In JSON, at the same place, which JSON writes `.values[1][0]`.
        let json = json_of::<deep::Node>(&chain("Node", &bad(5), 3));
        let e = same_error::<deep_coded::Node, deep::Node>(&text, Some(&json));
        assert_eq!((e.code, e.place()), (Code::RuleRejected, format!("${}", ".values[1][0]".repeat(at))));
    }
    // In a leaf, inside a map, a `Maybe` and an array: at its place.
    let text = r#"Tree(0, Fork { kids: { a: Tree(1, Fork { kids: {}, next: Some(Tree(2, Fork { kids: {}, next: None, nodes: [Node(1, [Node(-1, [])])] })), nodes: [] }) }, next: None, nodes: [] })"#;
    let e = same_error::<deep_coded::Tree, deep::Tree>(text, None);
    let place = "$[1].kids.a[1].next[0][1].nodes[0][1][0]";
    assert_eq!((e.code, e.place().as_str()), (Code::RuleRejected, place));
    assert_eq!(checked(&schema, "Tree", text), (e.code, place.to_owned()));
    let json = json_of::<deep::Tree>(&text.replace("-1", "5"));
    let e = same_error::<deep_coded::Tree, deep::Tree>(text, Some(&json));
    let place = "$.values[1].kids.a.values[1].next.values[1].nodes[0].values[1][0]";
    assert_eq!((e.code, e.place().as_str()), (Code::RuleRejected, place));
}

#[test]
fn a_rule_failing_deep_inside_a_copied_package_type_is_the_same_error() {
    let package =
        Package::make(include_str!("../packages/forest/package.haus"), include_str!("../packages/forest/schema.haus"));
    let app = include_str!("../forest.schema.haus");
    let sources = Sources::make("forest.schema.haus", [("forest.schema.haus", app)])
        .and_then(|s| s.with_packages([package.expect("package")]));
    let schema = Schema::compile(&sources.expect("sources")).expect("compiles");
    for at in [0, 1, DEPTH / 2, DEPTH - 1] {
        let bad = |n: i64| (0..DEPTH).map(|i| if i == at { n } else { 0 }).collect::<Vec<_>>();
        let text = format!("{{ trees: [{}] }}", chain("Tree", &bad(-1), 3));
        let e = same_error::<forest_coded::Forest, forest::Forest>(&text, None);
        assert_eq!((e.code, e.reason.as_str()), (Code::RuleRejected, "negative"));
        let place = format!("$.trees[0]{}", "[1][0]".repeat(at));
        assert_eq!(e.place(), place);
        assert_eq!(checked(&schema, "Forest", &text), (e.code, place));
        let json = json_of::<forest::Forest>(&format!("{{ trees: [{}] }}", chain("Tree", &bad(5), 3)));
        let e = same_error::<forest_coded::Forest, forest::Forest>(&text, Some(&json));
        let place = format!("$.trees[0]{}", ".values[1][0]".repeat(at));
        assert_eq!((e.code, e.place()), (Code::RuleRejected, place));
    }
}

#[test]
fn parts_are_checked_before_the_rule_around_them_codecs_too() {
    // Spec rules.md §9.1: a value's parts with their rules and codecs, then its rule, inside out.
    let cases = [
        // The codec rejects the inner 7 before the outer rule sees -1.
        ("Node(-1, [Node(7, [])])", (Code::CodecRejected, "$[1][0][0]"), (Code::RuleRejected, "$")),
        // The first part that fails, in order: a rule before a codec after it.
        ("Node(0, [Node(-1, []), Node(7, [])])", (Code::RuleRejected, "$[1][0]"), (Code::RuleRejected, "$[1][0]")),
        ("Node(0, [Node(7, []), Node(-1, [])])", (Code::CodecRejected, "$[1][0][0]"), (Code::RuleRejected, "$[1][1]")),
    ];
    for (text, with, without) in cases {
        let v = parse(text);
        let e = decode::<deep_coded::Node>(&v).expect_err(text);
        assert_eq!((e.code, e.place().as_str()), with, "{text}");
        let e = decode::<deep::Node>(&v).expect_err(text);
        assert_eq!((e.code, e.place().as_str()), without, "{text}");
    }
    let text = "{ trees: [Tree(Price(-1), [Tree(Price(7), [])])] }";
    let e = decode::<forest_coded::Forest>(&parse(text)).expect_err(text);
    assert_eq!((e.code, e.place().as_str()), (Code::CodecRejected, "$.trees[0][1][0][0]"));
    let e = decode::<forest::Forest>(&parse(text)).expect_err(text);
    assert_eq!((e.code, e.place().as_str()), (Code::RuleRejected, "$.trees[0]"));
}

/// `limits()` with a node limit of `max_nodes`.
fn nodes(max_nodes: usize) -> Encoder {
    Encoder::new(&Limits { max_nodes, ..limits() })
}

/// The fewest values `x` may write to encode: the smallest node limit it fits.
fn node_count<T: Encode>(x: &T) -> usize {
    let (mut low, mut high) = (1, 1 << 24);
    while low < high {
        let mid = (low + high) / 2;
        match x.encode_with(nodes(mid)) {
            Ok(_) => high = mid,
            Err(_) => low = mid + 1,
        }
    }
    low
}

/// Writing `ruled` and `plain` (the same values) as JSON with the node
/// limit at their count and one below: written, then the same error.
fn same_at_the_node_limit<T: ToJson, U: ToJson>(ruled: &T, plain: &U, count: usize) {
    // An encoder for each: one encoder's budget counts all it writes.
    let at = |max| (ruled.to_json_with(nodes(max)), plain.to_json_with(nodes(max)));
    let (r, p) = at(count);
    assert_eq!(r.expect("ruled, at the limit"), p.expect("plain, at the limit"));
    let (r, p) = at(count - 1);
    let (r, p) = (r.expect_err("ruled, over the limit"), p.expect_err("plain, over the limit"));
    assert_eq!(r.code, Code::TooManyNodes);
    assert_eq!(r, p);
}

#[test]
fn a_ruled_value_counts_each_value_once_against_the_node_limit() {
    // Checking the rules encodes the value, and writing it makes the JSON:
    // the node limit counts each value once (spec §7), as for the same
    // value without rules.
    let v = parse(&chain("Node", &[0; DEPTH], WIDTH));
    let plain: deep::Plain = decode(&v).expect("decodes");
    let count = node_count(&plain);
    let node: deep::Node = decode(&v).expect("decodes");
    assert_eq!(node_count(&node), count);
    same_at_the_node_limit(&node, &plain, count);
    let coded: deep_coded::Node = decode(&v).expect("decodes");
    same_at_the_node_limit(&coded, &plain, count);

    // A type with a rule it doesn't check itself (a prelude or package
    // type, or one with a codec): json::ser::ruled.
    struct Small;
    impl haus::Ruled for Small {
        const ID: &'static str = "test#Small";
        fn check(value: &Value) -> Result<(), String> {
            match value {
                Value::Array(items) if items.len() <= 1000 => Ok(()),
                _ => Err("too many".into()),
            }
        }
    }
    struct Checked(Vec<i64>);
    impl ToJson for Checked {
        fn to_json_with(&self, e: Encoder) -> Result<haus::Json, haus::EncodeError> {
            haus::json::ser::ruled::<Small, _>(&self.0, e)
        }
    }
    let items: Vec<i64> = (0..100).collect();
    same_at_the_node_limit(&Checked(items.clone()), &items, node_count(&items));
}
