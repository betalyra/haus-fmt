//! Repeated record keys: a copy of rust/haus/src/keys.rs, over keys of any
//! `AsRef<str>` (the tape parser keeps them borrowed from the input).

use std::collections::hash_map::RandomState;
use std::hash::BuildHasher;

pub(crate) const FEW: usize = 32;
const MAX_CHAIN: usize = 8;
const END: u32 = u32::MAX;

#[derive(Default)]
pub(crate) struct Keys {
    sketches: u64,
    heads: Vec<u32>,
    next: Vec<u32>,
    seeded: Option<RandomState>,
}

impl Keys {
    /// Adds `key`, the key after `before`, if none of them is the same: whether it is new.
    pub(crate) fn insert<K: AsRef<str>>(&mut self, before: &[K], key: &str) -> bool {
        let count = before.len() + 1;
        if self.heads.is_empty() && count <= FEW {
            let bit = 1 << sketch(key);
            let maybe = self.sketches & bit != 0;
            self.sketches |= bit;
            return !(maybe && before.iter().any(|k| k.as_ref() == key));
        }
        if 2 * count > self.heads.len() {
            self.rebuild(before, 4 * count);
        }
        let mut at = self.heads[self.bucket(key)];
        let mut walked = 0;
        while at != END {
            if before[at as usize].as_ref() == key {
                return false;
            }
            at = self.next[at as usize];
            walked += 1;
        }
        if walked > MAX_CHAIN && self.seeded.is_none() {
            self.seeded = Some(RandomState::new());
            self.rebuild(before, self.heads.len());
        }
        self.add(key, before.len());
        true
    }

    fn rebuild<K: AsRef<str>>(&mut self, keys: &[K], size: usize) {
        self.heads.clear();
        self.heads.resize(size.next_power_of_two().max(64), END);
        self.next.clear();
        for (i, k) in keys.iter().enumerate() {
            self.add(k.as_ref(), i);
        }
    }

    fn add(&mut self, key: &str, i: usize) {
        let bucket = self.bucket(key);
        self.next.push(self.heads[bucket]);
        self.heads[bucket] = i as u32;
    }

    fn bucket(&self, key: &str) -> usize {
        let hash = match &self.seeded {
            Some(state) => state.hash_one(key),
            None => cheap(key.as_bytes()),
        };
        (hash >> (64 - self.heads.len().trailing_zeros())) as usize
    }
}

fn sketch(key: &str) -> u32 {
    let b = key.as_bytes();
    let (first, last) = (b.first().copied().unwrap_or(0), b.last().copied().unwrap_or(0));
    (b.len() as u32).wrapping_mul(7).wrapping_add(u32::from(first) * 3).wrapping_add(u32::from(last)) % 64
}

fn cheap(key: &[u8]) -> u64 {
    let n = key.len();
    let word = |bytes: &[u8]| bytes.iter().rev().fold(0u64, |w, &c| w << 8 | u64::from(c));
    let (first, last) = match n {
        8.. => (word(&key[..8]), word(&key[n - 8..])),
        4..8 => (word(&key[..4]), word(&key[n - 4..])),
        _ => (word(key), 0),
    };
    let mixed = (first ^ last.rotate_left(32) ^ (n as u64)).wrapping_mul(0x9E37_79B9_7F4A_7C15);
    mixed ^ mixed >> 29
}
