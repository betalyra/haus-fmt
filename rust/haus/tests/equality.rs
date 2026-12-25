//! Equality and order (test-suite/equality/cases.haus, test-suite/README.md
//! "Equality and order", spec §2, §12): `equals` and `compare` of two values,
//! in both directions.

use haus::{Value, canonical, compare, equals};
use std::cmp::Ordering;
use std::path::Path;

#[test]
fn equality_and_order() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/equality/cases.haus");
    let cases = haus::parse(&std::fs::read_to_string(&path).unwrap()).unwrap();
    assert!(!cases.is_empty(), "no cases in {}", path.display());
    let failures: Vec<String> = cases
        .iter()
        .filter_map(|c| {
            let (Some(a), Some(b), Some(Value::Variant { tag: equal, .. }), Some(Value::Number(order))) =
                (c.get("a"), c.get("b"), c.get("equal"), c.get("order"))
            else {
                panic!("not a case: {}", canonical(c))
            };
            let equal = equal == "True";
            let order = match order.as_str() {
                "-1" => Ordering::Less,
                "0" => Ordering::Equal,
                "1" => Ordering::Greater,
                _ => panic!("not a case: {}", canonical(c)),
            };
            let got = (equals(a, b), equals(b, a), compare(a, b), compare(b, a));
            let want = (equal, equal, order, order.reverse());
            (got != want).then(|| {
                format!(
                    "a {} b {}: (equals(a, b), equals(b, a), compare(a, b), compare(b, a)) = {got:?}, expected {want:?}",
                    canonical(a),
                    canonical(b)
                )
            })
        })
        .collect();
    assert!(failures.is_empty(), "{} of {} cases failed:\n{}", failures.len(), cases.len(), failures.join("\n"));
}

#[test]
fn equality_ignores_key_order_at_every_level() {
    let a = haus::parse(r#"{ a: [1, { x: 1, y: Some({ p: "q", r: x"00" }) }], b: T { c: 1, d: 2 } }"#).unwrap();
    let b = haus::parse(r#"{ b: T { d: 2, c: 1 }, a: [1, { y: Some({ r: x"00", p: "q" }), x: 1 }] }"#).unwrap();
    assert!(haus::equals(&a[0], &b[0]) && haus::equals(&b[0], &a[0]));
    for other in ["{ a: [1, { x: 1, y: Some({ p: \"q\", r: x\"01\" }) }], b: T { c: 1, d: 2 } }", "{ a: 1, c: 2 }"] {
        let c = haus::parse(other).unwrap();
        assert!(!haus::equals(&a[0], &c[0]), "{other}");
    }
    // `T { … }` and `T({ … })` are one value; `T { … }` and `T({ … }, 1)` aren't.
    let [x, y, z] = ["T { a: 1 }", "T({ a: 1 })", "T({ a: 1 }, 1)"].map(|t| haus::parse(t).unwrap().remove(0));
    assert!(haus::equals(&x, &y) && !haus::equals(&x, &z));
}
