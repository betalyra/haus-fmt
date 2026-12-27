//! Checking values with programs built by hand (the text form is haus-fmt-schema's).

use super::*;
use crate::parse_one;

fn case(b: &Builder, ops: Operations, binds: &[ArgKind], conditions: Vec<Condition>) -> TypeRule {
    let clause = b.clause(ops, vec![], conditions, 0);
    let binds: Vec<Bind> = binds.iter().zip(0..).map(|(&kind, index)| Bind { of: 0, index, kind }).collect();
    let case = CaseClause::new("T".to_owned(), vec![], &binds, clause);
    TypeRule { tag: None, cases: vec![case] }
}

/// The rule `where T(a, …): result`, its arguments of the kinds `binds`.
fn rule(binds: &[ArgKind], result: impl FnOnce(&mut Builder, &mut Operations) -> Operand) -> Program {
    let (mut b, mut ops) = (Builder::default(), Operations::default());
    let result = result(&mut b, &mut ops);
    let rule = case(&b, ops, binds, vec![Condition::holds(result, None, vec![])]);
    let program = b.finish(vec![rule]);
    // A program is the same after its bytes.
    let read = Program::from_bytes(&program.to_bytes());
    assert_eq!(read.as_ref(), Some(&program));
    program
}

fn accepts(p: &Program, text: &str) -> bool {
    p.check(0, &parse_one(text).unwrap(), &mut 0).is_ok()
}

const A: Operand = Operand::Arg(0);

#[test]
fn integers_of_any_size_are_compared_by_value() {
    // u <= 18446744073709551615 and i in { -1, 10^30 }
    let huge = format!("1{}", "0".repeat(30));
    let p = rule(&[ArgKind::Exact, ArgKind::Exact], |b, ops| {
        let most = b.number("18446744073709551615");
        let elements = [b.number("-1"), b.number(&huge)];
        let set = b.set(&elements).unwrap();
        let (x, y) = (ops.add(Op::Compare(CmpOp::Le, A, most)), ops.add(Op::InSet(Operand::Arg(1), set)));
        ops.add(Op::And(x, y))
    });
    assert!(accepts(&p, &format!("T(18446744073709551615, {huge})")));
    assert!(accepts(&p, "T(0, -1)"));
    assert!(!accepts(&p, "T(18446744073709551616, -1)"));
    assert!(!accepts(&p, &format!("T(0, {huge}0)")));
}

#[test]
fn fractions_are_compared_exactly() {
    let p = rule(&[ArgKind::Exact], |b, ops| {
        let (lo, hi) = (b.number("-273.15"), b.number("0.25"));
        ops.add(Op::InRange(A, lo, hi))
    });
    for (n, want) in [
        ("-273.15", true),
        ("-273.150", true),
        ("-273.1500001", false),
        ("0.250", true),
        ("2.5e-1", true),
        ("0.2500000000000000000001", false),
    ] {
        assert_eq!(accepts(&p, &format!("T({n})")), want, "{n}");
    }
    // Two literals of one value are one.
    let mut b = Builder::default();
    assert_eq!(b.number("0.250"), b.number("0.25"));
    assert_ne!(b.number("0.25"), b.number("-0.25"));
}

#[test]
fn len_measures_texts_bytes_and_collections() {
    let long = |kind| {
        rule(&[kind], |_, ops| {
            let n = ops.add(Op::Len(A));
            ops.add(Op::Compare(CmpOp::Eq, n, Operand::Int(2)))
        })
    };
    let cases = [
        (ArgKind::Text, "\"é漢\"", "\"é\""),
        (ArgKind::Bytes, "x\"0102\"", "x\"01\""),
        (ArgKind::Collection, "[1, 2]", "[]"),
        (ArgKind::Collection, "{ a: 1, b: 2 }", "{ a: 1, b: 2, c: 3 }"),
    ];
    for (kind, two, other) in cases {
        assert!(accepts(&long(kind), &format!("T({two})")), "{two}");
        assert!(!accepts(&long(kind), &format!("T({other})")), "{other}");
    }
}

#[test]
fn a_length_beyond_the_default_limit_does_not_overflow() {
    // len(s) * 549755813887 > 0 loads: within 64 bits up to 16,777,216 (§6.5).
    let p = rule(&[ArgKind::Text], |_, ops| {
        let n = ops.add(Op::Len(A));
        let product = ops.add(Op::Mul(n, Operand::Int(549_755_813_887)));
        ops.add(Op::Compare(CmpOp::Gt, product, Operand::Int(0)))
    });
    let limits = crate::Limits { max_text_length: 1 << 26, ..crate::Limits::default() };
    let s = Value::string_with("a".repeat((1 << 24) + 1), &limits).unwrap();
    let v = Value::variant_with("T", vec![s], &limits).unwrap();
    assert_eq!(p.check(0, &v, &mut 0), Ok(()));
}

/// §6.5: the interval of `d = len(s) div 16777217` is `0..0`, so any product of it loads.
#[test]
fn a_product_beyond_any_width_is_exact() {
    const MOST: Operand = Operand::Int(i64::MAX);
    let limits = crate::Limits { max_text_length: 1 << 26, ..crate::Limits::default() };
    let s = Value::string_with("a".repeat((1 << 24) + 1), &limits).unwrap();
    let v = Value::variant_with("T", vec![s], &limits).unwrap();
    // `holds` of len(s), of d, and of d * (2^63 − 1) three times.
    let check = |holds: &dyn Fn(&mut Builder, &mut Operations, [Operand; 3]) -> Operand| {
        let p = rule(&[ArgKind::Text], |b, ops| {
            let n = ops.add(Op::Len(A));
            let d = ops.add(Op::Div(n, 16_777_217));
            let product = (0..3).fold(d, |x, _| ops.add(Op::Mul(x, MOST)));
            holds(b, ops, [n, d, product])
        });
        assert_eq!(p.check(0, &v, &mut 0), Ok(()));
    };
    let is = |ops: &mut Operations, x, n| ops.add(Op::Compare(CmpOp::Eq, x, Operand::Int(n)));
    check(&|_, ops, [.., p]| ops.add(Op::Compare(CmpOp::Gt, p, Operand::Int(0))));
    check(&|_, ops, [.., p]| ops.add(Op::Compare(CmpOp::Gt, p, MOST)));
    check(&|_, ops, [.., p]| {
        let below = ops.add(Op::Neg(p));
        ops.add(Op::InRange(Operand::Int(i64::MIN), below, p))
    });
    check(&|_, ops, [.., p]| {
        let rest = ops.add(Op::Mod(p, i64::MAX));
        is(ops, rest, 0)
    });
    check(&|_, ops, [.., p]| {
        let less = ops.add(Op::Sub(p, Operand::Int(1)));
        let one = ops.add(Op::Sub(p, less));
        is(ops, one, 1)
    });
    // Back within 64 bits: the quotients of the product by the same factors.
    check(&|_, ops, [_, d, p]| {
        let back = (0..3).fold(p, |x, _| ops.add(Op::Div(x, i64::MAX)));
        ops.add(Op::Compare(CmpOp::Eq, back, d))
    });
    check(&|b, ops, [.., p]| {
        let set = b.set(&[Operand::Int(0), MOST]).unwrap();
        let (one, found) = (ops.add(Op::Compare(CmpOp::Ne, p, MOST)), ops.add(Op::InSet(p, set)));
        let chosen = ops.add(Op::If(found, Operand::Int(0), p));
        let (same, not) = (ops.add(Op::Compare(CmpOp::Eq, chosen, p)), ops.add(Op::Not(found)));
        let both = ops.add(Op::And(same, not));
        ops.add(Op::And(one, both))
    });
    check(&|_, ops, [n, ..]| {
        let product = ops.add(Op::Mul(n, Operand::Int(536_870_911)));
        let odd = ops.add(Op::Mod(product, 2));
        is(ops, odd, 1)
    });
}

/// §7.2: `f11(len(s)) == 1` with `f1(x) = x` and `fi(x) = f(i−1)(x) + f(i−1)(x)` is 12 operations.
#[test]
fn equal_operations_are_one() {
    let (b, mut ops) = (Builder::default(), Operations::default());
    let n = ops.add(Op::Len(A));
    let doubled = (2..=11).fold(n, |x, _| ops.add(Op::Add(x, x)));
    let result = ops.add(Op::Compare(CmpOp::Eq, doubled, Operand::Int(1024)));
    let rule = case(&b, ops, &[ArgKind::Text], vec![Condition::holds(result, None, vec![])]);
    assert_eq!((rule.cases[0].clause.operations, rule.cases[0].clause.ops.len()), (12, 12));
    let p = b.finish(vec![rule]);
    assert!(accepts(&p, "T(\"a\")") && !accepts(&p, "T(\"ab\")"));
}

#[test]
fn operations_are_counted_as_written_and_run_as_needed() {
    let (mut b, mut ops) = (Builder::default(), Operations::default());
    // `1 + 2` is an operation, twice the same one; what no condition needs is none.
    let three = ops.add(Op::Add(Operand::Int(1), Operand::Int(2)));
    let unused = ops.add(Op::Neg(A));
    ops.add(Op::Compare(CmpOp::Eq, unused, three));
    let more = ops.add(Op::Compare(CmpOp::Gt, A, three));
    let less = ops.add(Op::Compare(CmpOp::Lt, A, Operand::Int(9)));
    // Two long literals, compared once and for all.
    let (x, y) = (b.text(&"x".repeat(9999)), b.text(&"y".repeat(9999)));
    let differ = ops.add(Op::Compare(CmpOp::Ne, x, y));
    let also = ops.add(Op::And(less, differ));
    let conditions = vec![
        Condition::holds(more, Some("more".into()), vec![]),
        Condition::holds(also, Some("less".into()), vec![]),
        Condition::holds(differ, None, vec![]),
    ];
    let rule = case(&b, ops, &[ArgKind::Int], conditions);
    let clause = &rule.cases[0].clause;
    assert_eq!((clause.operations, clause.ops.len()), (5, 3), "{clause:?}");
    let p = b.finish(vec![rule]);
    let check = |n: i64| p.check(0, &parse_one(&format!("T({n})")).unwrap(), &mut 0);
    assert_eq!(check(3), Err("more".to_owned()));
    assert_eq!(check(9), Err("less".to_owned()));
    assert_eq!(check(8), Ok(()));
}

#[test]
fn a_deep_condition_needs_no_stack() {
    let (b, mut ops) = (Builder::default(), Operations::default());
    let first = ops.add(Op::Compare(CmpOp::Eq, A, Operand::Int(1)));
    let deep = (0..200_000).fold(first, |c, _| ops.add(Op::Not(c)));
    let rule = case(&b, ops, &[ArgKind::Int], vec![Condition::holds(deep, None, vec![])]);
    assert_eq!(rule.cases[0].clause.operations, 200_001);
    let p = b.finish(vec![rule]);
    assert!(accepts(&p, "T(1)") && !accepts(&p, "T(2)"));
}

/// `s is {x: "a"*}? …`, by hand: one capture, `a` or nothing, then `x ?? long`.
#[test]
fn defaults_and_captures_are_compared_by_which_literal_they_are() {
    let mut b = Builder::default();
    let a = Class::new(vec![(97, 97)]);
    let follows =
        vec![Follow { targets: vec![1], crossing: vec![(1, 0)] }, Follow { targets: vec![1], crossing: vec![] }];
    let mut tags = Sequences::default();
    tags.of(&[Tag::Open(0)]);
    let finals = vec![Some(Sequences::NONE), Some(tags.of(&[Tag::Close(0)]))];
    let automaton = Automaton::new(vec![a], vec![0], follows, vec![0, 1], &tags, finals, 1).unwrap();
    let long = "é".repeat(1000);
    let (long, other) = (b.text(&long), b.text("aa"));
    let set = b.set(&[other, long]).unwrap();
    let mut ops = Operations::default();
    let x = ops.add(Op::Default(0, long));
    let known = ops.add(Op::InSet(x, set));
    let n = ops.add(Op::Len(x));
    let size = ops.add(Op::InRange(n, Operand::Int(2), Operand::Int(1000)));
    let matcher = Matcher { automaton, checks: vec![], bound: Some(3) };
    let conditions = vec![
        Condition::is(0, matcher, None),
        Condition::holds(known, Some("unknown".into()), vec![]),
        Condition::holds(size, Some("size".into()), vec![]),
    ];
    let clause = b.clause(ops, vec![Capture { run: 0, slot: 0, int: false }], conditions, 0);
    // Three operations and a set of two, which counts as two, the `is` and its capture.
    assert_eq!(clause.operations, 7);
    let case = CaseClause::new("T".to_owned(), vec![], &[Bind { of: 0, index: 0, kind: ArgKind::Text }], clause);
    let p = b.finish(vec![TypeRule { tag: None, cases: vec![case] }]);
    assert_eq!(Program::from_bytes(&p.to_bytes()).as_ref(), Some(&p));
    let check = |s: &str, steps: &mut u64| p.check(0, &parse_one(&format!("T(\"{s}\")")).unwrap(), steps);
    assert_eq!(check("", &mut 0), Ok(()));
    assert_eq!(check("aa", &mut 0), Ok(()));
    assert_eq!(check("aaa", &mut 0), Err("unknown".to_owned()));
    assert_eq!(check("aaaa", &mut 0), Err("longer than 3 characters".to_owned()));
    assert_eq!(check("b", &mut 0), Err(NO_MATCH.to_owned()));
    // A literal that stands for the value takes no steps for its characters.
    let mut steps = 0;
    check("", &mut steps).unwrap();
    assert_eq!(steps, 7);
    let mut steps = 0;
    check("aa", &mut steps).unwrap();
    // Two for each character of the match, and two for the lookup in a set of two.
    assert_eq!(steps, 7 + 2 * 2 + 2 * 2);
}

/// Names that no operation reads, and binders nested 60 deep: what a check
/// takes doesn't grow with the names.
#[test]
fn a_name_that_is_not_read_is_not_bound() {
    let (b, mut ops) = (Builder::default(), Operations::default());
    let same = ops.add(Op::Compare(CmpOp::Eq, Operand::Arg(700), Operand::Arg(3)));
    let conditions = vec![Condition::holds(same, None, vec![])];
    let clause = b.clause(ops, vec![], conditions, 60);
    let nested = (0..60).map(|of| Nested { of, index: 1 }).collect();
    let binds: Vec<Bind> =
        (0..1000).map(|i| Bind { of: if i == 3 { 0 } else { 60 }, index: i % 700, kind: ArgKind::Int }).collect();
    let case = CaseClause::new("T".to_owned(), nested, &binds, clause);
    let read = |index, of| Bind { of, index, kind: ArgKind::Int };
    assert_eq!(case.binds, [read(0, 60), read(3, 0)]);
    let p = b.finish(vec![TypeRule { tag: None, cases: vec![case] }]);
    assert_eq!(Program::from_bytes(&p.to_bytes()).as_ref(), Some(&p));
    let value = |inner: &str| format!("{}{inner}{}", "T(0, ".repeat(60), ", 0, 7)".repeat(60));
    let mut steps = 0;
    assert_eq!(p.check(0, &parse_one(&value("T(7)")).unwrap(), &mut steps), Ok(()));
    assert_eq!(steps, 61);
    assert!(!accepts(&p, &value("T(8)")) && !accepts(&p, "T(7)"));
}

/// An operation reads an argument once, also where both its operands are the argument (§7.5).
#[test]
fn a_comparison_with_itself_is_counted_once() {
    let p = rule(&[ArgKind::Exact, ArgKind::Exact], |b, ops| {
        let (x, y, most) = (Operand::Arg(0), Operand::Arg(1), b.number("9"));
        let (least, same, both) =
            (b.number("-1"), ops.add(Op::Compare(CmpOp::Le, x, x)), ops.add(Op::Compare(CmpOp::Ne, x, y)));
        let inside = ops.add(Op::InRange(x, least, most));
        let all = ops.add(Op::And(same, both));
        ops.add(Op::And(all, inside))
    });
    let x = format!("1.{}", "0".repeat(98));
    let mut steps = 0;
    assert_eq!(p.check(0, &parse_one(&format!("T({x}, 25)")).unwrap(), &mut steps), Ok(()));
    // Five operations; `x` in three of them, `y` in one.
    assert_eq!(steps, 5 + 3 * 100 + 2);
}

#[test]
fn sets_are_searched_whatever_their_order() {
    let words = ["zeta", "a", "mu", "alpha", "é", "漢", "mu"];
    let p = rule(&[ArgKind::Text, ArgKind::Int], |b, ops| {
        let elements: Vec<Operand> = words.iter().map(|w| b.text(w)).collect();
        let texts = b.set(&elements).unwrap();
        let ints = b.set(&[7, -3, 7, 0].map(Operand::Int)).unwrap();
        let (x, y) = (ops.add(Op::InSet(A, texts)), ops.add(Op::InSet(Operand::Arg(1), ints)));
        ops.add(Op::Or(x, y))
    });
    assert!(words.iter().all(|w| accepts(&p, &format!("T(\"{w}\", 1)"))));
    assert!(["", "zet", "zetas", "b", "e"].iter().all(|w| !accepts(&p, &format!("T(\"{w}\", 1)"))));
    assert!([7, -3, 0].iter().all(|n| accepts(&p, &format!("T(\"\", {n})"))));
    let mut b = Builder::default();
    let mixed = [b.text("a"), Operand::Int(1)];
    assert_eq!(b.set(&mixed), None);
}

#[test]
fn a_nan_fails_a_condition_that_names_it() {
    let (mut b, mut ops) = (Builder::default(), Operations::default());
    let most = b.number("90");
    let above = ops.add(Op::Compare(CmpOp::Gt, A, most));
    let fine = ops.add(Op::Not(above));
    let rule = case(&b, ops, &[ArgKind::Float], vec![Condition::holds(fine, None, vec![0])]);
    // The comparison, the `not` and the test for NaN.
    assert_eq!(rule.cases[0].clause.operations, 3);
    let p = b.finish(vec![rule]);
    assert!(accepts(&p, "T(90)") && accepts(&p, "T(NegInfinity)") && accepts(&p, "T(-0)"));
    assert!(!accepts(&p, "T(NaN)") && !accepts(&p, "T(Infinity)"));
}

#[test]
fn bytes_that_name_what_is_not_there_are_no_program() {
    let p = rule(&[ArgKind::Int], |_, ops| ops.add(Op::Compare(CmpOp::Eq, A, Operand::Int(1))));
    let bytes = p.to_bytes();
    assert_eq!(Program::from_bytes(&bytes[..bytes.len() - 1]), None);
    assert_eq!(Program::from_bytes(&[&bytes[..], &[0]].concat()), None);
    // Whatever a byte is changed to, what is read checks a value without a panic.
    for i in 0..bytes.len() {
        for b in 0..=255 {
            let mut bytes = bytes.clone();
            bytes[i] = b;
            if let Some(p) = Program::from_bytes(&bytes) {
                let _ = p.check(0, &parse_one("T(1)").unwrap(), &mut 0);
            }
        }
    }
}

/// Conditions of random operations that share their parts, with what one side
/// alone needs skipped, beside each operation computed when it is first read.
#[test]
fn skipping_what_is_not_needed_keeps_the_answer() {
    /// The value of `x`, a condition as 0 or 1.
    fn value(ops: &[Op], x: Operand, args: &[i64], known: &mut Vec<Option<i64>>) -> i64 {
        let i = match x {
            Operand::Int(n) => return n,
            Operand::Arg(i) => return args[i as usize],
            Operand::Op(i) => i as usize,
            _ => unreachable!("only these are made"),
        };
        if let Some(n) = known[i] {
            return n;
        }
        let mut v = |x| value(ops, x, args, known);
        let n = match ops[i] {
            Op::Add(a, b) => v(a) + v(b),
            Op::Mod(a, k) => v(a).rem_euclid(k),
            Op::Compare(_, a, b) => i64::from(v(a) < v(b)),
            Op::Not(a) => 1 - v(a),
            Op::And(a, b) => v(a) & v(b),
            Op::Or(a, b) => v(a) | v(b),
            Op::If(c, a, b) => {
                if v(c) == 1 {
                    v(a)
                } else {
                    v(b)
                }
            }
            _ => unreachable!("only these are made"),
        };
        known[i] = Some(n);
        n
    }
    let mut state = 0x9E37_79B9_7F4A_7C15u64;
    let mut random = |n: usize| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state % n as u64) as usize
    };
    let mut skips = 0;
    for _ in 0..2000 {
        let mut ops = Operations::default();
        let mut ints = vec![Operand::Arg(0), Operand::Arg(1), Operand::Int(3)];
        let mut tests = vec![ops.add(Op::Compare(CmpOp::Lt, Operand::Arg(0), Operand::Arg(1)))];
        for _ in 0..random(40) {
            let (a, b) = (ints[random(ints.len())], ints[random(ints.len())]);
            let (c, d, e) = (tests[random(tests.len())], tests[random(tests.len())], tests[random(tests.len())]);
            match random(8) {
                0 => ints.push(ops.add(Op::Add(a, b))),
                1 => ints.push(ops.add(Op::Mod(a, 5))),
                2 => ints.push(ops.add(Op::If(c, a, b))),
                3 => tests.push(ops.add(Op::Compare(CmpOp::Lt, a, b))),
                4 => tests.push(ops.add(Op::Not(c))),
                5 => tests.push(ops.add(Op::And(c, d))),
                6 => tests.push(ops.add(Op::Or(c, d))),
                _ => tests.push(ops.add(Op::If(c, d, e))),
            }
        }
        let results: Vec<Operand> = (0..1 + random(3)).map(|_| tests[random(tests.len())]).collect();
        let written = ops.clone().ops;
        let b = Builder::default();
        let conditions =
            results.iter().enumerate().map(|(i, &x)| Condition::holds(x, Some(i.to_string().into()), vec![]));
        let rule = case(&b, ops, &[ArgKind::Int, ArgKind::Int], conditions.collect());
        skips += rule.cases[0].clause.ops.iter().filter(|op| matches!(op, Op::Skip(..))).count();
        let p = b.finish(vec![rule]);
        assert_eq!(Program::from_bytes(&p.to_bytes()).as_ref(), Some(&p));
        for (x, y) in [(0, 0), (1, 2), (2, 1), (4, 8), (7, 3)] {
            let mut known = vec![None; written.len()];
            let failed = results.iter().position(|&r| value(&written, r, &[x, y], &mut known) == 0);
            let v = parse_one(&format!("T({x}, {y})")).unwrap();
            assert_eq!(p.check(0, &v, &mut 0).err(), failed.map(|i| i.to_string()), "{written:?} {results:?}");
        }
    }
    assert!(skips > 300, "{skips}");
}
