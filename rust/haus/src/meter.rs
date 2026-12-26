//! The meter of a decode (spec §9.8): the steps it takes, as §15 counts
//! them ("The cost of decoding"), and an end to one that takes more than any
//! schema that loads can need. That is a mistake in the binding, or in a
//! hand-written [`Decode`](crate::Decode) (one that decodes a value twice,
//! at each level), found before it grows with the input.
//!
//! The decoders of this crate count in their [`Decoder`](crate::Decoder). One
//! that walks a value with a schema itself (haus-fmt-schema) adds its steps
//! up, one and [`characters`] for each value and those of its rules
//! ([`crate::rules::Program::check`]), and fails with [`exceeded`] above
//! [`Input::most_steps`]:
//!
//! ```
//! let input = haus::meter::Input::of(&haus::parse_one("T(1, 2)").unwrap());
//! assert_eq!((input.values, input.characters), (3, 3));
//! assert_eq!(input.most_steps(), 225 * 3 + 65 * 3 + 1024);
//! assert_eq!(haus::meter::exceeded(1894).code, haus::ErrorCode::StepBudget);
//! ```

use crate::{DecodeError, ErrorCode, Json, Value};
use std::cell::Cell;
use std::sync::atomic::{AtomicU64, Ordering};

/// The most steps of a decode: for each value of the input (itself, the 96
/// operations of a clause and 128 `Secret`s), for each of its characters
/// (itself and the 64 steps of rules), and once.
pub(crate) const VALUE: u64 = 225;
pub(crate) const CHARACTER: u64 = 65;
pub(crate) const ONCE: u64 = 1024;

/// How much input there is: its values, and the characters of its strings,
/// numbers, tags and keys and the hex digits of its bytes. Characters are
/// counted as their bytes of UTF-8, here and in the steps, so that counting
/// takes no pass over the text; both sides of the comparison grow alike.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Input {
    pub values: u64,
    pub characters: u64,
}

impl Input {
    /// Of `v`, everything in it included.
    pub fn of(v: &Value) -> Input {
        let mut input = Input { values: 1, characters: characters(v) };
        let mut pending = vec![];
        let mut next = Some(v);
        while let Some(v) = next {
            // Those that hold others wait on a worklist; the rest are counted here.
            let mut part = |v: &'_ Value| {
                input.values += 1;
                input.characters += characters(v);
            };
            match v {
                Value::Array(items) | Value::Variant { args: items, .. } => {
                    items.iter().for_each(&mut part);
                    pending.extend(items.iter().filter(|v| holds_others(v)));
                }
                Value::Record(fields) => {
                    fields.iter().for_each(|(_, v)| part(v));
                    pending.extend(fields.iter().map(|(_, v)| v).filter(|v| holds_others(v)));
                }
                _ => {}
            }
            next = pending.pop();
        }
        input
    }

    /// Of `json`, everything in it included.
    pub fn of_json(json: &Json) -> Input {
        let mut input = Input::default();
        let mut pending = vec![json];
        while let Some(json) = pending.pop() {
            input.values += 1;
            input.characters += json_characters(json);
            match json {
                Json::Array(items) => pending.extend(items),
                Json::Object(members) => pending.extend(members.iter().map(|(_, v)| v)),
                _ => {}
            }
        }
        input
    }

    /// The most steps decoding it may take.
    pub fn most_steps(self) -> u64 {
        ONCE.saturating_add(self.values.saturating_mul(VALUE)).saturating_add(self.characters.saturating_mul(CHARACTER))
    }
}

fn holds_others(v: &Value) -> bool {
    match v {
        Value::Array(_) | Value::Record(_) => true,
        Value::Variant { args, .. } => !args.is_empty(),
        _ => false,
    }
}

/// The characters of `v` itself, its keys included, without those of its
/// parts: the steps its text takes, beside the one for the value.
#[inline]
pub fn characters(v: &Value) -> u64 {
    let n = match v {
        Value::Number(n) => n.len(),
        Value::String(s) => s.len(),
        Value::Bytes(b) => 2 * b.len(),
        Value::Array(_) => 0,
        Value::Record(fields) => fields.iter().map(|(k, _)| k.len()).sum(),
        Value::Variant { tag, .. } => tag.len(),
    };
    n as u64
}

/// [`characters`] of a JSON value.
pub(crate) fn json_characters(json: &Json) -> u64 {
    let n = match json {
        Json::Number(n) => n.len(),
        Json::String(s) => s.len(),
        Json::Object(members) => members.iter().map(|(k, _)| k.len()).sum(),
        Json::Null | Json::Bool(_) | Json::Array(_) => 0,
    };
    n as u64
}

/// The meter of one decode, as the [`Decoder`](crate::Decoder)s made for it
/// share it: its id, and the most steps it may take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub(crate) struct Meter {
    id: u64,
    most: u64,
}

/// How many ids a thread takes at once, so that decodes on several threads
/// don't wait for each other.
const IDS: u64 = 1 << 16;

/// Where the next thread's ids begin; none is 0, which is no decode.
static NEXT: AtomicU64 = AtomicU64::new(IDS);

thread_local! {
    /// The last id this thread gave.
    static LAST: Cell<u64> = const { Cell::new(IDS - 1) };
    /// The decode that counted last on this thread, and its steps.
    static STEPS: Cell<(u64, u64)> = const { Cell::new((0, 0)) };
}

impl Meter {
    /// Whether the decode has begun.
    pub fn is_running(self) -> bool {
        self.id != 0
    }

    /// The meter of a new decode of `input`. A decode begun inside another
    /// one (a codec's code) is counted on its own, and the one around it
    /// counts again from 0 when it continues.
    pub fn start(input: Input) -> Meter {
        let last = LAST.get();
        let id = match (last + 1).is_multiple_of(IDS) {
            true => NEXT.fetch_add(IDS, Ordering::Relaxed),
            false => last + 1,
        };
        LAST.set(id);
        Meter { id, most: input.most_steps() }
    }

    /// `n` more steps: `step-budget` above the most there may be.
    #[inline]
    pub fn count(self, n: u64) -> Result<(), DecodeError> {
        let (id, steps) = STEPS.get();
        let steps = if id == self.id { steps } else { 0 }.saturating_add(n);
        STEPS.set((self.id, steps));
        match steps <= self.most {
            true => Ok(()),
            false => Err(exceeded(self.most)),
        }
    }
}

/// The error of a decode that takes more than `most` steps (spec §9.8).
#[cold]
pub fn exceeded(most: u64) -> DecodeError {
    DecodeError::new(
        ErrorCode::StepBudget,
        format!("decoding takes more than {most} steps, more than any schema needs for this input"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Decode, Decoder};

    #[test]
    fn counts_the_input() {
        let of = |text: &str| {
            let input = Input::of(&crate::parse_one(text).unwrap());
            (input.values, input.characters)
        };
        // Spec §15: a record payload is a value, too.
        assert_eq!(of("T(1, 2)"), (3, 3));
        assert_eq!(of("T { a: 1 }"), (3, 3));
        assert_eq!(of(r#"[x"ab01", "abc", { key: None }]"#), (5, 14));
        let json = crate::json::parse(r#"{"a": [1, null], "b": "xyz"}"#).unwrap();
        assert_eq!(Input::of_json(&json), Input { values: 5, characters: 6 });
    }

    #[test]
    fn a_step_past_the_most_is_an_error() {
        let input = Input { values: 1, characters: 1 };
        let meter = Meter::start(input);
        assert_eq!(meter.count(VALUE + CHARACTER + ONCE), Ok(()));
        assert_eq!(meter.count(1).unwrap_err().code, ErrorCode::StepBudget);
        // Another decode counts on its own.
        assert_eq!(Meter::start(input).count(1), Ok(()));
    }

    /// An `Any`, and an unknown tag, count everything in them: read twice at
    /// each level, they are stopped as any other value is.
    #[test]
    fn raw_values_count_whole() {
        struct Raw;
        impl Decode for Raw {
            fn decode_with(v: &Value, d: Decoder) -> Result<Self, DecodeError> {
                let d = d.read(v)?;
                (0..600).try_for_each(|_| Value::decode_with(v, d).map(drop))?;
                Ok(Raw)
            }
        }
        impl crate::FromJson for Raw {
            fn from_json_with(json: &Json, d: Decoder) -> Result<Self, DecodeError> {
                let d = d.read_json(json)?;
                (0..600).try_for_each(|_| Value::from_json_with(json, d).map(drop))?;
                Ok(Raw)
            }
            fn from_json_with_value(json: &Json, d: Decoder) -> Result<crate::de::Seen<Self>, DecodeError> {
                Raw::from_json_with(json, d).map(|x| (x, None))
            }
        }
        let text = format!("[{}]", "1,".repeat(1000));
        let e = Raw::decode(&crate::parse_one(&text).unwrap()).err().unwrap();
        assert_eq!(e.code, ErrorCode::StepBudget);
        let json = format!("[{}\"a\"]", r#"{"_num":"1"},"#.repeat(1000));
        let e = crate::FromJson::from_json(&crate::json::parse(&json).unwrap()).map(|_: Raw| ()).unwrap_err();
        assert_eq!(e.code, ErrorCode::StepBudget);
    }

    /// A type that reads its value `N` times, at each level of nesting.
    struct Again<const N: usize>;

    impl<const N: usize> Decode for Again<N> {
        fn decode_with(v: &Value, d: Decoder) -> Result<Self, DecodeError> {
            (0..N).try_for_each(|_| crate::de::array(v, d, Again::<N>::decode_with).map(drop))?;
            Ok(Again)
        }
    }

    #[test]
    fn a_decoder_that_doubles_its_work_is_stopped() {
        let nested = |n: usize| crate::parse_one(&format!("[{}{}]", "[".repeat(n), "]".repeat(n))).unwrap();
        assert!(Again::<1>::decode(&nested(200)).is_ok());
        assert!(Again::<2>::decode(&nested(8)).is_ok());
        let e = Again::<2>::decode(&nested(40)).err().unwrap();
        assert_eq!(e.code, ErrorCode::StepBudget);
    }
}
