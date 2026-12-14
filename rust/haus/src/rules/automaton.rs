//! The position (Glushkov) automaton of a pattern, with the capture tags
//! crossed on its edges, and matching a text with it in one pass
//! (spec/rules.md §5.5, §9.6). haus-fmt-schema builds it when it loads a
//! schema, and proves it unambiguous: at most one path enters each position.

use std::cell::RefCell;

/// A set of code points: a bitmap for ASCII and, for the rest, sorted
/// disjoint ranges, searched in time logarithmic in their number (spec/rules.md §9.6).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Class {
    ascii: u128,
    ranges: Vec<(u32, u32)>,
    /// The code points from 128 on, as sorted maximal runs.
    wide: Vec<(u32, u32)>,
}

impl Class {
    /// The code points of `ranges`, both ends included.
    pub fn new(ranges: Vec<(u32, u32)>) -> Class {
        let ascii = ranges.iter().fold(0u128, |m, &(lo, hi)| (lo..=hi.min(127)).fold(m, |m, c| m | 1 << c));
        let mut wide: Vec<(u32, u32)> =
            ranges.iter().filter(|&&(lo, hi)| hi >= 128 && lo <= hi).map(|&(lo, hi)| (lo.max(128), hi)).collect();
        wide.sort_unstable();
        let mut runs: Vec<(u32, u32)> = Vec::with_capacity(wide.len());
        for (lo, hi) in wide {
            match runs.last_mut() {
                Some(last) if lo <= last.1.saturating_add(1) => last.1 = last.1.max(hi),
                _ => runs.push((lo, hi)),
            }
        }
        Class { ascii, ranges, wide: runs }
    }

    /// The ranges it was made of.
    pub fn ranges(&self) -> &[(u32, u32)] {
        &self.ranges
    }

    /// Its smallest code point.
    pub fn first(&self) -> Option<char> {
        match self.ascii {
            0 => self.wide.first().and_then(|&(lo, _)| char::from_u32(lo)),
            ascii => char::from_u32(ascii.trailing_zeros()),
        }
    }

    /// The smallest code point in both classes: a merge of their runs.
    pub fn meet(&self, other: &Class) -> Option<char> {
        if self.ascii & other.ascii != 0 {
            return char::from_u32((self.ascii & other.ascii).trailing_zeros());
        }
        let (mut i, mut j) = (0, 0);
        while let (Some(&(a, b)), Some(&(c, d))) = (self.wide.get(i), other.wide.get(j)) {
            if a.max(c) <= b.min(d) {
                return char::from_u32(a.max(c));
            }
            match b < d {
                true => i += 1,
                false => j += 1,
            }
        }
        None
    }

    #[inline]
    pub fn contains(&self, c: char) -> bool {
        let c = c as u32;
        match c < 128 {
            true => self.ascii >> c & 1 == 1,
            false => {
                // The first run that doesn't end below `c`: binary search.
                let i = self.wide.partition_point(|&(_, hi)| hi < c);
                self.wide.get(i).is_some_and(|&(lo, _)| lo <= c)
            }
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
    /// The ASCII transitions of the one-way states, derived from the rest.
    ascii: Box<Ascii>,
}

/// The ASCII characters grouped by the classes they are in, and per
/// one-way state and group the step it takes: a table look-up per character
/// where the text is ASCII and one path is live.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Ascii {
    /// Per ASCII character, its group.
    group: [u8; 128],
    /// How many groups there are.
    groups: usize,
    /// Per state and group (row-major), the step taken; empty if the table
    /// would be too large.
    steps: Vec<Step>,
    /// The tags crossed by the steps, by index (the first is none).
    tags: Vec<Vec<Tag>>,
}

/// A step from a one-way state on an ASCII character: the row of the
/// state reached ([`Step::NONE`] where there is none, or the state isn't
/// one-way) and the tags crossed, by index in [`Ascii::tags`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Step {
    row: u32,
    tags: u32,
}

impl Step {
    const NONE: u32 = u32::MAX;
}

impl Ascii {
    /// The most steps a table has (8 bytes each).
    const MAX_STEPS: usize = 1 << 15;

    fn new(classes: &[Class], edges: &[Vec<(u32, Vec<Tag>)>], one_way: &[bool]) -> Ascii {
        // The distinct ASCII parts of the classes: characters in the same ones form a group.
        let mut parts: Vec<u128> = classes.iter().map(|c| c.ascii).collect();
        parts.sort_unstable();
        parts.dedup();
        let signature = |c: usize| parts.iter().map(|&m| m >> c & 1 == 1).collect::<Vec<bool>>();
        // Per group, its signature and its first character.
        let mut found: Vec<(Vec<bool>, usize)> = Vec::new();
        let mut group = [0u8; 128];
        for (c, g) in group.iter_mut().enumerate() {
            let s = signature(c);
            let i = found.iter().position(|(seen, _)| *seen == s).unwrap_or_else(|| {
                found.push((s, c));
                found.len() - 1
            });
            *g = i as u8;
        }
        let mut tags: Vec<Vec<Tag>> = vec![vec![]];
        let mut steps = Vec::new();
        let fits = edges.len() * found.len() <= Ascii::MAX_STEPS;
        for (es, &one) in edges.iter().zip(one_way).filter(|_| fits) {
            for &(_, c) in &found {
                let taken = es.iter().find(|&&(t, _)| classes[t as usize].ascii >> c & 1 == 1).filter(|_| one);
                let row = |to: u32| to * found.len() as u32;
                steps.push(match taken {
                    None => Step { row: Step::NONE, tags: 0 },
                    Some((to, crossed)) if crossed.is_empty() => Step { row: row(*to), tags: 0 },
                    Some((to, crossed)) => {
                        tags.push(crossed.clone());
                        Step { row: row(*to), tags: (tags.len() - 1) as u32 }
                    }
                });
            }
        }
        Ascii { group, groups: found.len(), steps, tags }
    }

    /// From the state `p` at the offset `at`, the steps of the table while
    /// the text is ASCII and they lead somewhere, crossing their tags: the
    /// state and the offset reached.
    fn run(&self, p: usize, bytes: &[u8], mut at: usize, out: &mut [usize]) -> (usize, usize) {
        let mut row = p * self.groups;
        while let Some(&b) = bytes.get(at)
            && let Some(&g) = self.group.get(usize::from(b))
            && let Some(&step) = self.steps.get(row + usize::from(g))
            && step.row != Step::NONE
        {
            if step.tags != 0 {
                apply(out, &self.tags[step.tags as usize], at);
            }
            row = step.row as usize;
            at += 1;
        }
        (row / self.groups, at)
    }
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
        let one_way: Vec<bool> =
            edges.iter().map(|es| disjoint(es.iter().map(|&(t, _)| &classes[t as usize]))).collect();
        let ascii = Box::new(Ascii::new(&classes, &edges, &one_way));
        Automaton { classes, edges, finals, slots, one_way, ascii }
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
        out.clear();
        self.run_append(text, out)
    }

    /// [`Automaton::run`], adding the offsets to the end of `out` (2 per
    /// slot) if the text is accepted: whether it is; `out` is as it was if not.
    pub fn run_append(&self, text: &str, out: &mut Vec<usize>) -> bool {
        let base = out.len();
        out.resize(base + 2 * self.slots, ABSENT);
        let accepted = self.run_in(text, &mut out[base..]);
        if !accepted {
            out.truncate(base);
        }
        accepted
    }

    /// The run while one path is live, from the start: whether the text is
    /// accepted, its offsets in `out` (2 per slot).
    fn run_in(&self, text: &str, out: &mut [usize]) -> bool {
        let (mut p, mut at) = (0, 0);
        loop {
            (p, at) = self.ascii.run(p, text.as_bytes(), at, out);
            let Some(ch) = text[at..].chars().next() else { break };
            if !self.one_way[p] {
                return SCRATCH.with_borrow_mut(|s| self.run_many(text, p, at, s, out));
            }
            let next = self.edges[p].iter().find(|(t, _)| self.classes[*t as usize].contains(ch));
            let Some((t, tags)) = next else { return false };
            apply(out, tags, at);
            p = *t as usize;
            at += ch.len_utf8();
        }
        self.accept(p, text, out)
    }

    /// Whether the text may end in the state `p`, crossing its final tags.
    fn accept(&self, p: usize, text: &str, out: &mut [usize]) -> bool {
        match &self.finals[p] {
            Some(tags) => {
                apply(out, tags, text.len());
                true
            }
            None => false,
        }
    }

    /// The run from the state `p` at the offset `at`, where paths may split.
    fn run_many(&self, text: &str, p: usize, mut at: usize, s: &mut Scratch, out: &mut [usize]) -> bool {
        let k = 2 * self.slots;
        // One live path (its state; its offsets in `out`), or several (in `s`).
        let mut one = Some(p);
        let bytes = text.as_bytes();
        while at < bytes.len() {
            if let Some(p) = one {
                let (q, end) = self.ascii.run(p, bytes, at, out);
                (one, at) = (Some(q), end);
            }
            let Some(ch) = text[at..].chars().next() else { break };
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
            at += ch.len_utf8();
        }
        let state = match one {
            Some(p) => p,
            None => {
                let j = s.live.iter().position(|&p| self.finals[p as usize].is_some());
                let Some(j) = j else { return false };
                out.copy_from_slice(&s.offsets[j * k..(j + 1) * k]);
                s.live[j] as usize
            }
        };
        self.accept(state, text, out)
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

/// Whether no character is in two of `classes`: their runs, each class's
/// disjoint, sorted together and compared with their neighbours only
/// (`O(R log R)` for `R` runs in all).
fn disjoint<'c>(classes: impl Iterator<Item = &'c Class>) -> bool {
    let mut ascii = 0u128;
    let mut runs: Vec<(u32, u32)> = Vec::new();
    for c in classes {
        if ascii & c.ascii != 0 {
            return false;
        }
        ascii |= c.ascii;
        runs.extend_from_slice(&c.wide);
    }
    runs.sort_unstable();
    // Sorted by start: two runs meet only if some run meets the next one.
    runs.windows(2).all(|w| w[0].1 < w[1].0)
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
    for &t in tags {
        offsets[mark(t)] = at;
    }
}

/// The index of the offset a tag sets: a slot's start, or its end.
fn mark(t: Tag) -> usize {
    match t {
        Tag::Open(s) => 2 * s as usize,
        Tag::Close(s) => 2 * s as usize + 1,
    }
}
