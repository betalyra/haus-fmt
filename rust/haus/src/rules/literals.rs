//! The literals of a schema file's rules, prepared when the file is loaded
//! (spec/rules.md §7.2, "Literals of the schema"): each distinct string and
//! number once, so that two are compared by which one they are, the length
//! of each string counted, each number taken apart, each set sorted.

use super::code::Operand;
use std::cmp::Ordering;

/// The string and number literals and the sets of a file's rules, each by
/// its index in the order it was added ([`super::Builder`]).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Literals {
    texts: Vec<Text>,
    numbers: Vec<Numeral>,
    sets: Vec<Set>,
}

impl Literals {
    /// The strings `texts` and the decimal numbers `numbers`, each distinct,
    /// and the sets `sets` of them; None if a set has an element that isn't
    /// there, or elements of several kinds.
    pub fn new(texts: Vec<String>, numbers: Vec<String>, sets: &[Vec<Operand>]) -> Option<Literals> {
        let mut literals = Literals {
            texts: texts.into_iter().map(Text::new).collect(),
            numbers: numbers.into_iter().map(Numeral::new).collect(),
            sets: vec![],
        };
        literals.sets = sets.iter().map(|elements| Set::new(elements, &literals)).collect::<Option<_>>()?;
        Some(literals)
    }

    /// The string literals, by index.
    pub fn texts(&self) -> impl ExactSizeIterator<Item = &str> {
        self.texts.iter().map(|t| t.text.as_str())
    }

    /// The number literals compared with compared-only numbers, by index, as they were written.
    pub fn numbers(&self) -> impl ExactSizeIterator<Item = &str> {
        self.numbers.iter().map(|n| n.text.as_str())
    }

    /// The elements of each set, by index: each once, in an order of their own.
    pub fn sets(&self) -> impl ExactSizeIterator<Item = Vec<Operand>> {
        self.sets.iter().map(|set| match set {
            Set::Ints(ints) => ints.iter().map(|&n| Operand::Int(n)).collect(),
            Set::Texts { by_index, .. } => by_index.iter().map(|&i| Operand::Text(i)).collect(),
            Set::Numbers(ids) => ids.iter().map(|&i| Operand::Number(i)).collect(),
        })
    }

    /// Whether the literal, or the set, that `x` names is there.
    pub(super) fn has(&self, x: Operand) -> bool {
        match x {
            Operand::Text(i) => (i as usize) < self.texts.len(),
            Operand::Number(i) => (i as usize) < self.numbers.len(),
            _ => true,
        }
    }

    pub(super) fn has_set(&self, set: u32) -> bool {
        (set as usize) < self.sets.len()
    }

    pub(super) fn text(&self, i: u32) -> &Text {
        &self.texts[i as usize]
    }

    pub(super) fn number(&self, i: u32) -> &Numeral {
        &self.numbers[i as usize]
    }

    pub(super) fn set(&self, i: u32) -> &Set {
        &self.sets[i as usize]
    }

    pub(super) fn add_text(&mut self, text: &str) -> u32 {
        self.texts.push(Text::new(text.to_owned()));
        self.texts.len() as u32 - 1
    }

    pub(super) fn add_number(&mut self, number: Numeral) -> u32 {
        self.numbers.push(number);
        self.numbers.len() as u32 - 1
    }

    pub(super) fn add_set(&mut self, elements: &[Operand]) -> Option<u32> {
        let set = Set::new(elements, self)?;
        self.sets.push(set);
        Some(self.sets.len() as u32 - 1)
    }
}

/// A string literal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Text {
    pub text: String,
    /// Its code points.
    pub chars: usize,
}

impl Text {
    fn new(text: String) -> Text {
        Text { chars: text.chars().count(), text }
    }

    /// Its order beside `s` in a set: by length first, so that a text is
    /// read only beside literals as long as it is.
    pub fn order(&self, s: &str) -> Ordering {
        self.text.len().cmp(&s.len()).then_with(|| self.text.as_str().cmp(s))
    }
}

/// The elements of `in { … }`, sorted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum Set {
    Ints(Vec<i64>),
    /// By index for a literal, by [`Text::order`] for a text of the value.
    Texts {
        by_index: Vec<u32>,
        by_text: Vec<u32>,
    },
    /// By value.
    Numbers(Vec<u32>),
}

/// How many operations looking a value up in a set of `k` elements counts
/// as, and how many steps for each character of a text or a number that is
/// looked up (spec/rules.md §7.4, §7.5): one, and one for each time the
/// search halves the set.
pub fn set_operations(k: usize) -> u64 {
    1 + u64::from(k.max(1).next_power_of_two().ilog2())
}

impl Set {
    /// [`set_operations`] of the elements it searches: at most what those written count as.
    pub fn operations(&self) -> u64 {
        set_operations(match self {
            Set::Ints(ints) => ints.len(),
            Set::Texts { by_text, .. } => by_text.len(),
            Set::Numbers(ids) => ids.len(),
        })
    }

    fn new(elements: &[Operand], literals: &Literals) -> Option<Set> {
        fn sorted<T: Ord>(elements: &[Operand], pick: impl Fn(Operand) -> Option<T>) -> Option<Vec<T>> {
            let mut all = elements.iter().map(|&x| pick(x)).collect::<Option<Vec<T>>>()?;
            all.sort_unstable();
            all.dedup();
            Some(all)
        }
        match elements.first() {
            // Every element is beyond 64 bits (§6.5).
            None => Some(Set::Ints(vec![])),
            Some(Operand::Int(_)) => sorted(elements, |x| match x {
                Operand::Int(n) => Some(n),
                _ => None,
            })
            .map(Set::Ints),
            Some(Operand::Text(_)) => {
                let by_index = sorted(elements, |x| match x {
                    Operand::Text(i) if literals.has(x) => Some(i),
                    _ => None,
                })?;
                let mut by_text = by_index.clone();
                by_text.sort_unstable_by(|&a, &b| literals.text(a).order(&literals.text(b).text));
                Some(Set::Texts { by_index, by_text })
            }
            Some(_) => {
                let mut ids = sorted(elements, |x| match x {
                    Operand::Number(i) if literals.has(x) => Some(i),
                    _ => None,
                })?;
                ids.sort_by(|&a, &b| literals.number(a).parts().cmp(&literals.number(b).parts()));
                Some(Set::Numbers(ids))
            }
        }
    }
}

/// A number literal, taken apart.
#[derive(Debug, Clone, PartialEq)]
pub(super) struct Numeral {
    text: String,
    negative: bool,
    digits: Vec<u8>,
    lead: i128,
    /// Its value as a float, exact where it is compared with one (§6.6).
    pub float: f64,
}

/// Its float is never NaN: it is a number literal's.
impl Eq for Numeral {}

impl Numeral {
    pub fn new(text: String) -> Numeral {
        let Parts { negative, whole, fraction, lead } = Parts::of(&text);
        let digits = [whole, fraction].concat();
        let float = text.parse().ok().filter(|x: &f64| !x.is_nan()).unwrap_or(0.0);
        Numeral { negative, digits, lead, float, text }
    }

    pub fn parts(&self) -> Parts<'_> {
        Parts { negative: self.negative, whole: &self.digits, fraction: &[], lead: self.lead }
    }

    /// The same for two numerals of one value.
    pub fn key(&self) -> (bool, Vec<u8>, i128) {
        (self.negative, self.digits.clone(), self.lead)
    }
}

/// A decimal number literal (`-12.50e-3`): its sign, its significant digits
/// (no zeros around them, and none for zero), those before the point and
/// those after it, and the place of the first of them before the point.
#[derive(Debug, Clone, Copy)]
pub(super) struct Parts<'a> {
    negative: bool,
    whole: &'a [u8],
    fraction: &'a [u8],
    lead: i128,
}

impl<'a> Parts<'a> {
    pub fn of(s: &'a str) -> Parts<'a> {
        let (minus, s) = match s.strip_prefix('-') {
            Some(rest) => (true, rest),
            None => (false, s),
        };
        let (mantissa, exponent) = match s.split_once(['e', 'E']) {
            Some((mantissa, e)) => (mantissa, e.parse::<i128>().unwrap_or(0)),
            None => (s, 0),
        };
        let (whole, fraction) = mantissa.split_once('.').unwrap_or((mantissa, ""));
        let whole = whole.trim_start_matches('0');
        let fraction = fraction.trim_end_matches('0');
        let (whole, fraction, lead) = match (whole, fraction) {
            ("", f) => {
                let digits = f.trim_start_matches('0');
                ("", digits, digits.len() as i128 - f.len() as i128)
            }
            (w, "") => (w.trim_end_matches('0'), "", w.len() as i128),
            (w, f) => (w, f, w.len() as i128),
        };
        let zero = whole.is_empty() && fraction.is_empty();
        let lead = if zero { 0 } else { lead + exponent };
        Parts { negative: minus && !zero, whole: whole.as_bytes(), fraction: fraction.as_bytes(), lead }
    }

    /// Two numbers by value: `19.90` equals `19.9`, `-0` equals `0`. In time
    /// linear in their literals: no number is scaled.
    pub fn cmp(&self, other: &Parts) -> Ordering {
        let sign = |p: &Parts| match (p.whole.is_empty() && p.fraction.is_empty(), p.negative) {
            (true, _) => 0,
            (false, true) => -1,
            (false, false) => 1,
        };
        sign(self).cmp(&sign(other)).then_with(|| {
            // Without zeros at the end, digit by digit, the shorter as if padded with zeros.
            let magnitude = self
                .lead
                .cmp(&other.lead)
                .then_with(|| self.whole.iter().chain(self.fraction).cmp(other.whole.iter().chain(other.fraction)));
            if self.negative { magnitude.reverse() } else { magnitude }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::{Parts, set_operations};
    use std::cmp::Ordering::*;

    #[test]
    fn a_set_counts_the_halvings_of_its_elements() {
        let of = [1, 2, 3, 4, 5, 8, 9, 180, 256, 257, 4000].map(set_operations);
        assert_eq!(of, [1, 2, 3, 3, 4, 4, 5, 9, 9, 10, 13]);
    }

    #[test]
    fn decimals_compare_by_value() {
        let cases = [
            ("19.90", "19.9", Equal),
            ("-0", "0", Equal),
            ("0.000", "0", Equal),
            ("-0.0e5", "0", Equal),
            ("1e2", "100", Equal),
            ("1.5e1", "15", Equal),
            ("100", "1e3", Less),
            ("-1", "0", Less),
            ("-2", "-1", Less),
            ("0.1", "0.09", Greater),
            ("0.001", "0.0009", Greater),
            ("18446744073709551615", "18446744073709551614", Greater),
            ("99999999999999999999", "9223372036854775807", Greater),
            ("1e-3", "0.001", Equal),
            ("123.456", "123.4561", Less),
            ("1000", "999.9", Greater),
            ("10", "1e1", Equal),
            ("10.5", "1.05e1", Equal),
            ("-1e-2", "-0.02", Greater),
            // No number is scaled to the other's exponent.
            ("1e6000", "1e-6000", Greater),
            ("1e99999999999999999999", "2", Greater),
        ];
        for (a, b, want) in cases {
            assert_eq!(Parts::of(a).cmp(&Parts::of(b)), want, "{a} vs {b}");
            assert_eq!(Parts::of(b).cmp(&Parts::of(a)), want.reverse(), "{b} vs {a}");
        }
    }
}
