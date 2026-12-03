//! The position (Glushkov) automaton of a pattern, with the capture tags
//! crossed on its edges, and matching a text with it in one pass
//! (spec/rules.md §5.5, §9.6). haus-fmt-schema builds it when it loads a
//! schema, and proves it unambiguous: at most one path enters each position.

use std::cell::RefCell;

/// A set of code points: a bitmap for ASCII and ranges for the rest.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Class {
    ascii: u128,
    ranges: Vec<(u32, u32)>,
}

impl Class {
    /// The code points of `ranges`, both ends included.
    pub fn new(ranges: Vec<(u32, u32)>) -> Class {
        let ascii = ranges.iter().fold(0u128, |m, &(lo, hi)| (lo..=hi.min(127)).fold(m, |m, c| m | 1 << c));
        Class { ascii, ranges }
    }

    /// The ranges it was made of.
    pub fn ranges(&self) -> &[(u32, u32)] {
        &self.ranges
    }

    #[inline]
    pub fn contains(&self, c: char) -> bool {
        let c = c as u32;
        match c < 128 {
            true => self.ascii >> c & 1 == 1,
            false => self.ranges.iter().any(|&(lo, hi)| lo <= c && c <= hi),
        }
    }
}

/// A capture's opening or closing, crossed on an edge: the capture (or the
/// use of a named pattern with conditions) by its slot.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Tag {
    Open(u16),
    Close(u16),
}

/// An automaton: state 0 is the start, states 1… are the positions, each
/// reading one character of its class.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Automaton {
    /// Per state, the characters it reads (the start's is empty).
    pub classes: Vec<Class>,
    /// Per state, its edges: the target and the tags crossed.
    pub edges: Vec<Vec<(u32, Vec<Tag>)>>,
    /// Per state, the tags crossed when the text ends there, if it may.
    pub finals: Vec<Option<Vec<Tag>>>,
    /// How many captures (and uses of named patterns with conditions) it tags.
    pub slots: usize,
}

/// The offset of a capture that took no part in the match.
pub const ABSENT: usize = usize::MAX;

impl Automaton {
    /// Runs over `text` (in one pass, one path per position): the byte
    /// offsets of each slot's start and end on the accepting path
    /// ([`ABSENT`] where a capture took no part), or None if the text is not
    /// accepted.
    pub fn run(&self, text: &str) -> Option<Vec<usize>> {
        SCRATCH.with_borrow_mut(|s| self.run_in(text, s))
    }

    fn run_in(&self, text: &str, s: &mut Scratch) -> Option<Vec<usize>> {
        // The live states, and beside them their offsets (`k` per path).
        let k = 2 * self.slots;
        s.live.clear();
        s.live.push(0);
        s.offsets.clear();
        s.offsets.resize(k, ABSENT);
        if s.stamp.len() < self.classes.len() {
            s.stamp.resize(self.classes.len(), 0);
        }
        for (at, ch) in text.char_indices() {
            s.step += 1;
            s.next_live.clear();
            s.next_offsets.clear();
            for (j, &src) in s.live.iter().enumerate() {
                for (target, tags) in &self.edges[src as usize] {
                    let t = *target as usize;
                    // A second path into a position: impossible when unambiguous.
                    if s.stamp[t] == s.step || !self.classes[t].contains(ch) {
                        continue;
                    }
                    s.stamp[t] = s.step;
                    s.next_live.push(*target);
                    s.next_offsets.extend_from_slice(&s.offsets[j * k..(j + 1) * k]);
                    let base = s.next_offsets.len() - k;
                    apply(&mut s.next_offsets[base..], tags, at);
                }
            }
            if s.next_live.is_empty() {
                return None;
            }
            std::mem::swap(&mut s.live, &mut s.next_live);
            std::mem::swap(&mut s.offsets, &mut s.next_offsets);
        }
        s.live.iter().enumerate().find_map(|(j, &p)| {
            self.finals[p as usize].as_ref().map(|tags| {
                let mut out = s.offsets[j * k..(j + 1) * k].to_vec();
                apply(&mut out, tags, text.len());
                out
            })
        })
    }
}

/// Buffers reused between runs: the live paths, and a stamp per state
/// (stamps grow across runs, so they never need clearing).
#[derive(Default)]
struct Scratch {
    live: Vec<u32>,
    offsets: Vec<usize>,
    next_live: Vec<u32>,
    next_offsets: Vec<usize>,
    stamp: Vec<u64>,
    step: u64,
}

thread_local! {
    static SCRATCH: RefCell<Scratch> = RefCell::default();
}

fn apply(offsets: &mut [usize], tags: &[Tag], at: usize) {
    for t in tags {
        match *t {
            Tag::Open(s) => offsets[2 * s as usize] = at,
            Tag::Close(s) => offsets[2 * s as usize + 1] = at,
        }
    }
}
