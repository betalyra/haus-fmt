//! Integers of any size, for the few that leave 64 bits: with a text limit
//! above the default one, a sum of lengths can (spec/rules.md §6.5). No fixed
//! width holds them all: `len(s) div 16777217` may be multiplied by 2⁶³ − 1
//! again and again, as its interval stays `0..0`. One factor is always a
//! literal, so a result has at most 64 bits more for each operation.

use std::cmp::Ordering;

/// An integer: its sign, and the digits of its magnitude in base 2⁶⁴, the
/// lowest first and no zero last. Zero has no digits and isn't negative.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Wide {
    negative: bool,
    digits: Vec<u64>,
}

impl From<i64> for Wide {
    fn from(n: i64) -> Wide {
        Wide::new(n < 0, vec![n.unsigned_abs()])
    }
}

impl Wide {
    fn new(negative: bool, mut digits: Vec<u64>) -> Wide {
        while digits.last() == Some(&0) {
            digits.pop();
        }
        Wide { negative: negative && !digits.is_empty(), digits }
    }

    /// The integer, if it fits 64 bits.
    pub fn narrow(&self) -> Option<i64> {
        let magnitude = match self.digits[..] {
            [] => 0,
            [digit] => i128::from(digit),
            _ => return None,
        };
        i64::try_from(if self.negative { -magnitude } else { magnitude }).ok()
    }

    pub fn plus(&self, other: &Wide) -> Wide {
        let (a, b) = (&self.digits, &other.digits);
        match (self.negative == other.negative, order(a, b)) {
            (true, _) => Wide::new(self.negative, sum(a, b)),
            (false, Ordering::Less) => Wide::new(other.negative, difference(b, a)),
            (false, _) => Wide::new(self.negative, difference(a, b)),
        }
    }

    pub fn minus(&self, other: &Wide) -> Wide {
        self.plus(&Wide::new(!other.negative, other.digits.clone()))
    }

    pub fn times(&self, other: &Wide) -> Wide {
        let mut digits = vec![0; self.digits.len() + other.digits.len()];
        for (i, &a) in self.digits.iter().enumerate() {
            let mut carry = 0;
            for (j, &b) in other.digits.iter().enumerate() {
                let n = u128::from(a) * u128::from(b) + u128::from(digits[i + j]) + u128::from(carry);
                [digits[i + j], carry] = split(n);
            }
            digits[i + other.digits.len()] = carry;
        }
        Wide::new(self.negative != other.negative, digits)
    }

    /// The quotient by a positive `k`, rounded down, and the remainder, `0..k−1`.
    pub fn divided(&self, k: i64) -> (Wide, Wide) {
        let by = u128::from(k.max(1).unsigned_abs());
        let (mut digits, mut rest) = (self.digits.clone(), 0);
        for digit in digits.iter_mut().rev() {
            let n = rest << 64 | u128::from(*digit);
            // Below 2⁶⁴, as `rest` is below `by`.
            (*digit, rest) = ((n / by) as u64, n % by);
        }
        let magnitude = Wide::new(false, digits);
        let (quotient, rest) = match (self.negative, rest) {
            (false, _) => (magnitude, rest),
            (true, 0) => (Wide::from(0).minus(&magnitude), 0),
            (true, _) => (Wide::from(-1).minus(&magnitude), by - rest),
        };
        (quotient, Wide::new(false, vec![rest as u64]))
    }
}

impl Ord for Wide {
    fn cmp(&self, other: &Wide) -> Ordering {
        match (self.negative, other.negative) {
            (false, false) => order(&self.digits, &other.digits),
            (true, true) => order(&other.digits, &self.digits),
            (a, b) => b.cmp(&a),
        }
    }
}

impl PartialOrd for Wide {
    fn partial_cmp(&self, other: &Wide) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// The lowest digit of `n`, and the one after it.
fn split(n: u128) -> [u64; 2] {
    [n as u64, (n >> 64) as u64]
}

fn order(a: &[u64], b: &[u64]) -> Ordering {
    a.len().cmp(&b.len()).then_with(|| a.iter().rev().cmp(b.iter().rev()))
}

fn sum(a: &[u64], b: &[u64]) -> Vec<u64> {
    let digit = |of: &[u64], i: usize| u128::from(of.get(i).copied().unwrap_or(0));
    let mut carry = 0;
    let mut digits: Vec<u64> = (0..a.len().max(b.len()))
        .map(|i| {
            let [low, high] = split(digit(a, i) + digit(b, i) + u128::from(carry));
            carry = high;
            low
        })
        .collect();
    digits.push(carry);
    digits
}

/// `a − b`, where `b` is not above `a`.
fn difference(a: &[u64], b: &[u64]) -> Vec<u64> {
    let mut borrow = false;
    a.iter()
        .enumerate()
        .map(|(i, &x)| {
            let (n, below) = x.overflowing_sub(b.get(i).copied().unwrap_or(0));
            let (n, again) = n.overflowing_sub(u64::from(borrow));
            borrow = below || again;
            n
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wide(n: i128) -> Wide {
        Wide::new(n < 0, split(n.unsigned_abs()).into())
    }

    /// Beside `i128`, on the integers near each power of two.
    #[test]
    fn computes_as_i128_does_where_it_fits() {
        let near = |bits: u32| (-2..=2).map(move |by| (1i128 << bits) + by).flat_map(|n| [n, -n]);
        let all: Vec<i128> = [0, 1, 7, 62, 63, 64, 65, 100, 125].into_iter().flat_map(near).collect();
        for &a in &all {
            assert_eq!(wide(a).narrow(), i64::try_from(a).ok(), "{a}");
            for &b in &all {
                let (x, y) = (wide(a), wide(b));
                assert_eq!(x.plus(&y), wide(a + b), "{a} + {b}");
                assert_eq!(x.minus(&y), wide(a - b), "{a} - {b}");
                assert_eq!(x.cmp(&y), a.cmp(&b), "{a} and {b}");
                if let Some(product) = a.checked_mul(b) {
                    assert_eq!(x.times(&y), wide(product), "{a} * {b}");
                }
                if let Some(k) = i64::try_from(b).ok().filter(|&k| k > 0) {
                    assert_eq!(x.divided(k), (wide(a.div_euclid(b)), wide(a.rem_euclid(b))), "{a} by {b}");
                }
            }
        }
    }

    #[test]
    fn grows_past_any_width() {
        let k = i64::MAX;
        for start in [1, -1] {
            let mut n = Wide::from(start);
            (0..96).for_each(|_| n = n.times(&Wide::from(k)));
            assert_eq!(n.digits.len(), 95);
            for _ in 0..96 {
                let (quotient, rest) = n.divided(k);
                assert_eq!(rest, Wide::from(0));
                n = quotient;
            }
            assert_eq!(n.narrow(), Some(start));
        }
    }
}
