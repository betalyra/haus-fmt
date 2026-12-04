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
    /// Per state, whether the classes of its targets are disjoint: from it,
    /// a character leads to at most one state.
    one_way: Vec<bool>,
}

/// The offset of a capture that took no part in the match.
pub const ABSENT: usize = usize::MAX;

impl Automaton {
    /// The automaton with these states, edges and final tags, tagging `slots` slots.
    pub fn new(
        classes: Vec<Class>,
        edges: Vec<Vec<(u32, Vec<Tag>)>>,
        finals: Vec<Option<Vec<Tag>>>,
        slots: usize,
    ) -> Automaton {
        let one_way = edges.iter().map(|es| disjoint(es.iter().map(|&(t, _)| &classes[t as usize]))).collect();
        Automaton { classes, edges, finals, slots, one_way }
    }

    /// Runs over `text` (in one pass, one path per position): the byte
    /// offsets of each slot's start and end on the accepting path
    /// ([`ABSENT`] where a capture took no part), or None if the text is not
    /// accepted.
    pub fn run(&self, text: &str) -> Option<Vec<usize>> {
        let mut out = Vec::new();
        self.run_into(text, &mut out).then_some(out)
    }

    /// [`Automaton::run`], writing the offsets into `out` (2 per slot,
    /// cleared first): whether the text is accepted.
    pub fn run_into(&self, text: &str, out: &mut Vec<usize>) -> bool {
        SCRATCH.with_borrow_mut(|s| self.run_in(text, s, out))
    }

    fn run_in(&self, text: &str, s: &mut Scratch, out: &mut Vec<usize>) -> bool {
        let k = 2 * self.slots;
        out.clear();
        out.resize(k, ABSENT);
        // One live path (its state; its offsets in `out`), or several (in `s`).
        let mut one = Some(0usize);
        for (at, ch) in text.char_indices() {
            match one {
                Some(p) if self.one_way[p] => {
                    let next = self.edges[p].iter().find(|(t, _)| self.classes[*t as usize].contains(ch));
                    let Some((t, tags)) = next else { return false };
                    apply(out, tags, at);
                    one = Some(*t as usize);
                }
                _ => {
                    if let Some(p) = one.take() {
                        s.start(p as u32, out);
                    }
                    if !self.step(s, at, ch, k) {
                        return false;
                    }
                    if let [p] = s.live[..]
                        && self.one_way[p as usize]
                    {
                        out.copy_from_slice(&s.offsets);
                        one = Some(p as usize);
                    }
                }
            }
        }
        let (state, offsets) = match one {
            Some(p) => (p, &mut *out),
            None => {
                let j = s.live.iter().position(|&p| self.finals[p as usize].is_some());
                let Some(j) = j else { return false };
                out.copy_from_slice(&s.offsets[j * k..(j + 1) * k]);
                (s.live[j] as usize, &mut *out)
            }
        };
        match &self.finals[state] {
            Some(tags) => {
                apply(offsets, tags, text.len());
                true
            }
            None => false,
        }
    }

    /// One character `ch` at `at` read by every live path in `s`: whether one is left.
    fn step(&self, s: &mut Scratch, at: usize, ch: char, k: usize) -> bool {
        if s.stamp.len() < self.classes.len() {
            s.stamp.resize(self.classes.len(), 0);
        }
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
        std::mem::swap(&mut s.live, &mut s.next_live);
        std::mem::swap(&mut s.offsets, &mut s.next_offsets);
        !s.live.is_empty()
    }
}

/// Whether no character is in two of `classes`.
fn disjoint<'c>(classes: impl Iterator<Item = &'c Class>) -> bool {
    let mut ascii = 0u128;
    let mut ranges: Vec<(u32, u32)> = Vec::new();
    for c in classes {
        let wide = c.ranges.iter().filter(|&&(_, hi)| hi >= 128).map(|&(lo, hi)| (lo.max(128), hi));
        if ascii & c.ascii != 0 || wide.clone().any(|(lo, hi)| ranges.iter().any(|&(a, b)| lo <= b && a <= hi)) {
            return false;
        }
        ascii |= c.ascii;
        ranges.extend(wide);
    }
    true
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

impl Scratch {
    /// One live path, at state `p` with `offsets`.
    fn start(&mut self, p: u32, offsets: &[usize]) {
        self.live.clear();
        self.live.push(p);
        self.offsets.clear();
        self.offsets.extend_from_slice(offsets);
    }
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
