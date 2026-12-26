//! The position (Glushkov) automaton of a pattern, with the capture tags
//! crossed on its edges, and matching a text with it in one pass
//! (spec/rules.md §5.5, §9.6). haus-fmt-schema builds it when it loads a
//! schema, and proves it unambiguous: at most one path enters each position.
//!
//! The targets that read a character are found by two rows of bits over the
//! states: those that may follow the state, and those whose sets hold the
//! character, whose row is looked up once for all live paths, in time
//! logarithmic in the sets' runs. Never by trying each edge, nor each run of
//! a set. Meeting the two rows takes a word for each 64 states, where §9.6
//! asks for a logarithm of the targets' runs: the load cost allows no pattern
//! more than 2,888 positions, so that is at most 46 words, met eight at a
//! time, and takes no longer than the search it stands for: measured from a
//! state with 1,444 targets, 35 ns to find and enter one, beside 40 ns for
//! one binary search of as many sorted runs.

use super::code::Place;
use std::cell::RefCell;
use std::collections::HashMap;

/// A set of code points, as its maximal runs in order.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Class {
    runs: Vec<(u32, u32)>,
}

impl Class {
    /// The code points of `ranges`, both ends included.
    pub fn new(mut ranges: Vec<(u32, u32)>) -> Class {
        ranges.retain(|(lo, hi)| lo <= hi);
        ranges.sort_unstable();
        ranges.dedup_by(|next, run| {
            let joined = next.0 <= run.1.saturating_add(1);
            if joined {
                run.1 = run.1.max(next.1);
            }
            joined
        });
        Class { runs: ranges }
    }

    /// Its maximal runs, in order.
    pub fn runs(&self) -> &[(u32, u32)] {
        &self.runs
    }

    /// Its smallest code point.
    pub fn first(&self) -> Option<char> {
        self.runs.first().and_then(|&(lo, _)| char::from_u32(lo))
    }

    /// The smallest code point in both classes: a merge of their runs.
    pub fn meet(&self, other: &Class) -> Option<char> {
        let (mut i, mut j) = (0, 0);
        while let (Some(&(a, b)), Some(&(c, d))) = (self.runs.get(i), other.runs.get(j)) {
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
}

/// A capture's opening or closing, crossed on an edge: the capture (or the
/// use of a named pattern with conditions) by its slot.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Tag {
    Open(u32),
    Close(u32),
}

/// Sequences of tags, each named by the number of its first: a tag, and the
/// number of the sequence after it. They share their ends, and equal ones are
/// one: in a pattern of `n` captures that may all read the empty text, `n²`
/// pairs of positions cross up to `2n` tags each.
#[derive(Debug, Clone, Default)]
pub struct Sequences {
    all: Vec<(Tag, u32)>,
    /// Those that go on with a sequence, and those of one tag, are a list: its
    /// first by the number of that sequence plus 1, and the one after each
    /// ([`Sequences::NONE`] at the end). They are few, as a clause has at most
    /// 96 slots (spec/rules.md §7.4).
    onto: Vec<u32>,
    beside: Vec<u32>,
}

impl Sequences {
    /// The number of the empty sequence.
    pub const NONE: u32 = u32::MAX;

    /// The sequence of `tag`, then those of `rest`.
    pub fn before(&mut self, tag: Tag, rest: u32) -> u32 {
        self.onto.resize(self.all.len() + 1, Sequences::NONE);
        let first = &mut self.onto[rest.wrapping_add(1) as usize];
        let mut known = *first;
        while let Some(&(other, _)) = self.all.get(known as usize) {
            if other == tag {
                return known;
            }
            known = self.beside[known as usize];
        }
        self.beside.push(std::mem::replace(first, self.all.len() as u32));
        self.all.push((tag, rest));
        *first
    }

    /// The sequence of these tags.
    pub fn of(&mut self, tags: &[Tag]) -> u32 {
        tags.iter().rev().fold(Sequences::NONE, |rest, &tag| self.before(tag, rest))
    }

    /// The tags of the sequence `at`, in order.
    pub fn tags(&self, at: u32) -> impl Iterator<Item = Tag> {
        walk(&self.all, at)
    }

    /// How many there are.
    pub fn len(&self) -> usize {
        self.all.len()
    }

    pub fn is_empty(&self) -> bool {
        self.all.is_empty()
    }
}

/// The tags of the sequence `at` of `all`, each a tag and the number of the sequence after it.
fn walk(all: &[(Tag, u32)], at: u32) -> impl Iterator<Item = Tag> {
    std::iter::successors(all.get(at as usize), |(_, rest)| all.get(*rest as usize)).map(|(tag, _)| *tag)
}

/// The states a path may go on to from a state, in order, and the tags it
/// crosses on the way to those where it crosses any: the number of their
/// sequence.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Follow {
    pub targets: Vec<u32>,
    pub crossing: Vec<(u32, u32)>,
}

impl Follow {
    /// The sequence of tags crossed on the way to `target`, if any is.
    fn crossed(&self, target: u32) -> Option<u32> {
        let i = self.crossing.binary_search_by_key(&target, |(t, _)| *t).ok()?;
        Some(self.crossing[i].1)
    }
}

/// An automaton: state 0 is the start, states 1… are the positions, each
/// reading one character of its class.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Automaton {
    /// The sets its positions read, each once.
    pub classes: Vec<Class>,
    /// Per position (state 1 on), its class.
    pub reads: Vec<u32>,
    /// The targets of the states, those that several states share once.
    pub follows: Vec<Follow>,
    /// Per state, its targets.
    pub follow: Vec<u32>,
    /// The sequences of tags that are crossed ([`Sequences`]), each after the one it goes on with.
    tags: Box<[(Tag, u32)]>,
    /// Per state, the sequence of tags crossed when the text ends there, if it may.
    pub finals: Vec<Option<u32>>,
    /// How many captures (and uses of named patterns with conditions) it tags.
    pub slots: usize,
    /// What a match looks up, derived from the rest.
    lookup: Box<Lookup>,
}

/// The code points cut at the ends of the classes' runs, and grouped by the
/// positions that read them (§9.6's note, the second part).
#[doc(hidden)]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Alphabet {
    /// Per ASCII character, its group.
    ascii: [u32; 128],
    /// Where the group changes, from code point 128 on, in order.
    wide: Vec<(u32, u32)>,
    /// Per group, the row of the states that read it; group 0 is read by none.
    rows: Vec<u64>,
    words: usize,
}

impl Alphabet {
    /// For positions that read the classes `reads` (state 1 on).
    pub fn new(classes: &[Class], reads: &[u32]) -> Alphabet {
        let words = (reads.len() + 1).div_ceil(64);
        let mut members: Vec<Vec<usize>> = vec![vec![]; classes.len()];
        for (p, &c) in reads.iter().enumerate() {
            members[c as usize].push(p + 1);
        }
        let mut bounds: Vec<u32> = vec![0, 128];
        bounds.extend(classes.iter().flat_map(|c| c.runs.iter().flat_map(|&(lo, hi)| [lo, hi + 1])));
        bounds.sort_unstable();
        bounds.dedup();
        let at = |b: u32| bounds.partition_point(|&x| x < b);
        // Per piece between two bounds, the row of the states that read it.
        let mut pieces = vec![0u64; bounds.len() * words];
        for (c, states) in classes.iter().zip(&members).filter(|(_, m)| !m.is_empty()) {
            for piece in c.runs.iter().flat_map(|&(lo, hi)| at(lo)..at(hi + 1)) {
                let row = &mut pieces[piece * words..(piece + 1) * words];
                states.iter().for_each(|s| row[s / 64] |= 1 << (s % 64));
            }
        }
        let mut rows = vec![0u64; words];
        let mut groups: HashMap<&[u64], u32> = HashMap::from([(&pieces[..0], 0)]);
        let none = vec![0u64; words];
        groups.insert(&none, 0);
        let of: Vec<u32> = pieces
            .chunks(words)
            .map(|row| {
                let next = (rows.len() / words) as u32;
                *groups.entry(row).or_insert_with(|| {
                    rows.extend_from_slice(row);
                    next
                })
            })
            .collect();
        let mut ascii = [0; 128];
        for (c, group) in ascii.iter_mut().enumerate() {
            *group = of[bounds.partition_point(|&x| x <= c as u32) - 1];
        }
        let mut wide: Vec<(u32, u32)> = bounds.iter().copied().zip(of).filter(|(b, _)| *b >= 128).collect();
        wide.dedup_by_key(|&mut (_, group)| group);
        Alphabet { ascii, wide, rows, words }
    }

    /// How many groups there are, the empty one included.
    pub fn groups(&self) -> usize {
        self.rows.len() / self.words
    }

    /// The row of the states that read the characters of a group.
    pub fn row(&self, group: usize) -> &[u64] {
        &self.rows[group * self.words..(group + 1) * self.words]
    }

    fn group(&self, c: char) -> u32 {
        match self.ascii.get(c as usize) {
            Some(&group) => group,
            // The last change at or before `c`; the first is at 128.
            None => self.wide[self.wide.partition_point(|&(at, _)| at <= c as u32) - 1].1,
        }
    }
}

/// What a match looks up.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Lookup {
    alphabet: Alphabet,
    /// Per follow, its targets as a row of bits: the words that have any.
    spans: Vec<Span>,
    targets: Vec<u64>,
    /// Beside `targets`, those reached by crossing tags; empty if there are none.
    crossing: Vec<u64>,
    /// Per state, whether each character leads to at most one state from it,
    /// by `steps`.
    one_way: Vec<bool>,
    /// Per state and group (row-major), the step taken from a one-way state;
    /// empty if the table would be too large.
    steps: Vec<Move>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Span {
    /// Its first word in a row over the states, and how many there are.
    first: u32,
    len: u32,
    /// Where its words are in [`Lookup::targets`].
    at: u32,
}

/// A step from a one-way state: the row of the state reached
/// ([`Move::NONE`] where there is none) and the tags crossed: 0 for none,
/// else 1 more than their index.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Move {
    row: u32,
    tags: u32,
}

impl Move {
    const NONE: Move = Move { row: u32::MAX, tags: 0 };
}

/// The most steps a table has (8 bytes each): enough for every pattern of a
/// rule that matches one text with as many patterns as its steps for a
/// character allow (spec/rules.md §7.5), 32, which the load budget keeps
/// below 512 positions each. Without a table, a step looks through a row of
/// the states.
const MAX_STEPS: usize = 1 << 18;

impl Lookup {
    fn new(classes: &[Class], reads: &[u32], follows: &[Follow], follow: &[u32]) -> Lookup {
        let alphabet = Alphabet::new(classes, reads);
        let (mut spans, mut targets, mut crossing) = (vec![], vec![], vec![]);
        for f in follows {
            let first = f.targets.first().map_or(0, |t| t / 64);
            let len = f.targets.last().map_or(0, |t| t / 64 + 1 - first);
            let at = targets.len();
            spans.push(Span { first, len, at: at as u32 });
            targets.resize(at + len as usize, 0);
            crossing.resize(at + len as usize, 0);
            let set = |row: &mut Vec<u64>, t: u32| row[at + (t / 64 - first) as usize] |= 1 << (t % 64);
            f.targets.iter().for_each(|&t| set(&mut targets, t));
            f.crossing.iter().for_each(|&(t, _)| set(&mut crossing, t));
        }
        if follows.iter().all(|f| f.crossing.is_empty()) {
            crossing.clear();
        }
        let mut lookup = Lookup { alphabet, spans, targets, crossing, one_way: vec![], steps: vec![] };
        lookup.table(follows, follow);
        lookup
    }

    /// The table of steps, if it isn't too large.
    fn table(&mut self, follows: &[Follow], follow: &[u32]) {
        let groups = self.alphabet.groups();
        if follow.len() * groups > MAX_STEPS {
            self.one_way = vec![false; follow.len()];
            return;
        }
        // Per follow, its steps by group; None if a character leads to several states.
        let rows: Vec<Option<Vec<Move>>> = (follows.iter().enumerate())
            .map(|(f, edges)| {
                let step = |g: usize| {
                    let (mut to, mut found) = (0, 0);
                    self.reading(f as u32, g, |t, _| (to, found) = (t, found + 1));
                    match found {
                        0 => Some(Move::NONE),
                        1 => Some(Move { row: to * groups as u32, tags: edges.crossed(to).map_or(0, |tags| tags + 1) }),
                        _ => None,
                    }
                };
                (0..groups).map(step).collect()
            })
            .collect();
        self.one_way = follow.iter().map(|&f| rows[f as usize].is_some()).collect();
        self.steps =
            follow.iter().flat_map(|&f| rows[f as usize].clone().unwrap_or_else(|| vec![Move::NONE; groups])).collect();
    }

    /// The targets of the follow `f` that read the characters of `group`,
    /// each with whether the path crosses tags on the way.
    #[inline]
    fn reading(&self, f: u32, group: usize, mut found: impl FnMut(u32, bool)) {
        let Span { first, len, at } = self.spans[f as usize];
        let (first, at, len) = (first as usize, at as usize, len as usize);
        let targets = &self.targets[at..at + len];
        let holds = &self.alphabet.row(group)[first..first + len];
        let mut look = |w: usize| {
            let mut both = targets[w] & holds[w];
            while both != 0 {
                let bit = both.trailing_zeros();
                let crosses = self.crossing.get(at + w).is_some_and(|c| c >> bit & 1 == 1);
                found((first + w) as u32 * 64 + bit, crosses);
                both &= both - 1;
            }
        };
        let (blocks, rest) = targets.as_chunks::<BLOCK>();
        let (blocks_held, _) = holds.as_chunks::<BLOCK>();
        for (i, (t, h)) in blocks.iter().zip(blocks_held).enumerate() {
            if t.iter().zip(h).fold(0, |any, (t, h)| any | t & h) != 0 {
                (i * BLOCK..(i + 1) * BLOCK).for_each(&mut look);
            }
        }
        (len - rest.len()..len).for_each(&mut look);
    }
}

/// How many words of two rows are met at once, before each is looked at.
const BLOCK: usize = 8;

/// Where the run of one path stopped.
enum Stopped {
    /// At the end of the text, in this state at this place.
    End(usize, Place),
    /// Nothing reads the next character.
    Dead,
    /// In this state at this place, from where a character may lead to several.
    Splits(usize, Place),
}

impl Automaton {
    /// The automaton with these states, tagging `slots` slots; None if a
    /// class, a target, a sequence of tags or a slot it names isn't there.
    /// Its own sequences are those of `tags` that are crossed, numbered in the
    /// order in which they are: equal patterns have equal automata.
    pub fn new(
        classes: Vec<Class>,
        reads: Vec<u32>,
        mut follows: Vec<Follow>,
        follow: Vec<u32>,
        tags: &Sequences,
        mut finals: Vec<Option<u32>>,
        slots: usize,
    ) -> Option<Automaton> {
        let states = reads.len() + 1;
        let known = follow.len() == states
            && finals.len() == states
            && tags.all.iter().all(|(Tag::Open(s) | Tag::Close(s), _)| (*s as usize) < slots)
            && finals.iter().flatten().all(|&end| end == Sequences::NONE || (end as usize) < tags.len())
            && reads.iter().all(|&c| (c as usize) < classes.len())
            && classes.iter().all(|c| c.runs.iter().all(|&(_, hi)| hi <= char::MAX as u32))
            && follow.iter().all(|&f| (f as usize) < follows.len())
            && follows.iter().all(|f| {
                f.targets.iter().all(|&t| t > 0 && (t as usize) < states)
                    && f.targets.is_sorted()
                    && f.crossing.is_sorted_by_key(|(t, _)| *t)
                    && f.crossing
                        .iter()
                        .all(|&(t, crossed)| f.targets.binary_search(&t).is_ok() && (crossed as usize) < tags.len())
            });
        known.then(|| {
            let mut own = Renumbered::new(tags);
            follows.iter_mut().flat_map(|f| &mut f.crossing).for_each(|(_, crossed)| *crossed = own.number(*crossed));
            finals.iter_mut().flatten().for_each(|end| *end = own.number(*end));
            let tags = own.out.into();
            let lookup = Box::new(Lookup::new(&classes, &reads, &follows, &follow));
            Automaton { classes, reads, follows, follow, tags, finals, slots, lookup }
        })
    }

    /// Runs over `text` in one pass: the places of each slot's start and end
    /// on the accepting path ([`Place::ABSENT`] where it took no part), or
    /// None if the text is not accepted.
    pub fn run(&self, text: &str) -> Option<Vec<[Place; 2]>> {
        let mut places = vec![[Place::ABSENT; 2]; self.slots];
        self.run_into(text, &mut places, &mut 0).then_some(places)
    }

    /// [`Automaton::run`], the places written to `out`, whose slots are all
    /// absent before: whether the text is accepted. The steps it takes (§7.5:
    /// a live path looked up, and one entered, for each character) are added
    /// to `steps`.
    pub(super) fn run_into(&self, text: &str, out: &mut [[Place; 2]], steps: &mut u64) -> bool {
        let end = match self.single(0, text, Place { byte: 0, chars: 0 }, out, steps) {
            Stopped::End(p, at) => Some((p, at)),
            Stopped::Dead => None,
            Stopped::Splits(p, at) => SCRATCH.with_borrow_mut(|s| self.several(p, text, at, s, out, steps)),
        };
        match end.and_then(|(p, at)| Some((self.finals[p]?, at))) {
            Some((tags, at)) => {
                self.apply(out, tags, at);
                true
            }
            None => false,
        }
    }

    /// The run of one path, in the state `p` at the place `from`, while each
    /// character leads to one state at most: a look-up in the table for each.
    fn single(&self, p: usize, text: &str, from: Place, out: &mut [[Place; 2]], steps: &mut u64) -> Stopped {
        let lookup = &*self.lookup;
        let (bytes, groups) = (text.as_bytes(), lookup.alphabet.groups());
        let (mut row, mut at, mut read) = (p * groups, from.byte, 0);
        let place = |byte, read| Place { byte, chars: from.chars + read };
        let stopped = loop {
            if !lookup.one_way[row / groups] {
                break Stopped::Splits(row / groups, place(at, read));
            }
            let Some(&b) = bytes.get(at) else { break Stopped::End(row / groups, place(at, read)) };
            let (group, width) = match lookup.alphabet.ascii.get(usize::from(b)) {
                Some(&group) => (group, 1),
                None => {
                    let c = text[at..].chars().next().unwrap_or_default();
                    (lookup.alphabet.group(c), c.len_utf8())
                }
            };
            let next = lookup.steps[row + group as usize];
            if next == Move::NONE {
                break Stopped::Dead;
            }
            if next.tags != 0 {
                self.apply(out, next.tags - 1, place(at, read));
            }
            row = next.row as usize;
            at += width;
            read += 1;
        };
        *steps += 2 * read as u64;
        stopped
    }

    /// The run from the state `p` at the place `at`, where paths may split:
    /// the state the accepted path ends in, and the end of the text; the
    /// places of the path's slots in `out`.
    fn several(
        &self,
        p: usize,
        text: &str,
        mut at: Place,
        s: &mut Scratch,
        out: &mut [[Place; 2]],
        steps: &mut u64,
    ) -> Option<(usize, Place)> {
        s.start(p as u32);
        while let Some(c) = text[at.byte..].chars().next() {
            if let [live] = s.live[..]
                && self.lookup.one_way[live.state as usize]
            {
                self.settle(live.path, &s.log, out);
                match self.single(live.state as usize, text, at, out, steps) {
                    Stopped::End(p, end) => return Some((p, end)),
                    Stopped::Dead => return None,
                    Stopped::Splits(p, next) => {
                        at = next;
                        s.start(p as u32);
                        continue;
                    }
                }
            }
            let group = self.lookup.alphabet.group(c) as usize;
            let Scratch { live, next, log, .. } = s;
            next.clear();
            for from in live.iter() {
                let follow = self.follow[from.state as usize];
                self.lookup.reading(follow, group, |state, crosses| {
                    let path = match crosses {
                        true => {
                            log.push(Crossed { before: from.path, follow, target: state, at });
                            (log.len() - 1) as u32
                        }
                        false => from.path,
                    };
                    next.push(Path { state, path });
                });
            }
            *steps += (live.len() + next.len()) as u64;
            std::mem::swap(live, next);
            // More paths than states enter only a pattern that is ambiguous, which none that loaded is.
            if s.live.is_empty() || s.live.len() > self.follow.len() {
                return None;
            }
            s.compact();
            at = Place { byte: at.byte + c.len_utf8(), chars: at.chars + 1 };
        }
        let end = s.live.iter().find(|l| self.finals[l.state as usize].is_some())?;
        self.settle(end.path, &s.log, out);
        Some((end.state as usize, at))
    }

    /// The tags the path `path` crossed, applied to the places of its slots.
    fn settle(&self, path: u32, log: &[Crossed], out: &mut [[Place; 2]]) {
        let entry = |i: u32| log.get(i as usize);
        let mut crossed: Vec<&Crossed> = std::iter::successors(entry(path), |c| entry(c.before)).collect();
        while let Some(c) = crossed.pop() {
            if let Some(tags) = self.follows[c.follow as usize].crossed(c.target) {
                self.apply(out, tags, c.at);
            }
        }
    }

    /// The tags of the sequence `tags`, crossed at `at`: a slot's start or end is where its tag is crossed.
    fn apply(&self, places: &mut [[Place; 2]], tags: u32, at: Place) {
        for tag in self.tags(tags) {
            match tag {
                Tag::Open(s) => places[s as usize][0] = at,
                Tag::Close(s) => places[s as usize][1] = at,
            }
        }
    }

    /// The tags of a sequence that [`Follow::crossing`] or [`Automaton::finals`] names.
    pub fn tags(&self, sequence: u32) -> impl Iterator<Item = Tag> {
        walk(&self.tags, sequence)
    }
}

/// The sequences of an automaton, taken from those of a pattern as they are met.
struct Renumbered<'a> {
    from: &'a [(Tag, u32)],
    /// The new number of each; [`Sequences::NONE`] until it is met.
    to: Vec<u32>,
    out: Vec<(Tag, u32)>,
}

impl Renumbered<'_> {
    fn new(from: &Sequences) -> Renumbered<'_> {
        Renumbered { from: &from.all, to: vec![Sequences::NONE; from.len()], out: vec![] }
    }

    /// The new number of the sequence `at`, those it goes on with numbered before it.
    fn number(&mut self, at: u32) -> u32 {
        let (mut new, mut next) = (vec![], at);
        let mut rest = loop {
            match self.to.get(next as usize) {
                None => break Sequences::NONE,
                Some(&Sequences::NONE) => {
                    new.push(next as usize);
                    next = self.from[next as usize].1;
                }
                Some(&known) => break known,
            }
        };
        for i in new.into_iter().rev() {
            self.out.push((self.from[i].0, rest));
            rest = self.out.len() as u32 - 1;
            self.to[i] = rest;
        }
        rest
    }
}

/// A live path: its state, and the last edge with tags that it took.
#[derive(Clone, Copy)]
struct Path {
    state: u32,
    path: u32,
}

/// No edge.
const NOTHING: u32 = u32::MAX;

/// An edge with tags that a path took, before the character at `at`: the
/// one before it on the path, and which edge.
struct Crossed {
    before: u32,
    follow: u32,
    target: u32,
    at: Place,
}

/// Buffers reused between runs: the live paths, and the edges with tags they
/// took, which paths share (§9.6, "Captures").
#[derive(Default)]
struct Scratch {
    live: Vec<Path>,
    next: Vec<Path>,
    log: Vec<Crossed>,
    /// The length of `log` at which the edges of paths that ended are dropped.
    full: usize,
}

impl Scratch {
    /// The most edges logged before those of paths that ended are dropped.
    const LOG: usize = 4096;

    /// One live path, at state `state`, that took no edge with tags.
    fn start(&mut self, state: u32) {
        self.live.clear();
        self.live.push(Path { state, path: NOTHING });
        self.log.clear();
        self.full = Scratch::LOG;
    }

    /// Drops the edges that no live path took, once there are many: in all
    /// a constant times the edges logged.
    fn compact(&mut self) {
        if self.log.len() < self.full {
            return;
        }
        let mut kept = vec![false; self.log.len()];
        for l in &self.live {
            let mut at = l.path;
            while at != NOTHING && !std::mem::replace(&mut kept[at as usize], true) {
                at = self.log[at as usize].before;
            }
        }
        // Each edge is after the one before it on its path.
        let mut moved = vec![NOTHING; self.log.len()];
        let mut log = Vec::with_capacity(Scratch::LOG);
        for (i, c) in std::mem::take(&mut self.log).into_iter().enumerate().filter(|(i, _)| kept[*i]) {
            moved[i] = log.len() as u32;
            log.push(Crossed { before: moved.get(c.before as usize).copied().unwrap_or(NOTHING), ..c });
        }
        self.live.iter_mut().for_each(|l| l.path = moved.get(l.path as usize).copied().unwrap_or(NOTHING));
        self.full = (4 * log.len()).max(Scratch::LOG);
        self.log = log;
    }
}

thread_local! {
    static SCRATCH: RefCell<Scratch> = RefCell::default();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(chars: &str) -> Class {
        Class::new(chars.chars().map(|c| (c as u32, c as u32)).collect())
    }

    fn follow(targets: &[u32]) -> Follow {
        Follow { targets: targets.to_vec(), crossing: vec![] }
    }

    /// `(ab)* "a" (ab)*n`: which `a` is the one, only the end of the text says.
    fn nth_from_the_end(n: u32) -> Automaton {
        // State 0 the start, 1 the star, 2 the `a`, the last one final.
        let last = n + 2;
        let after = |state: u32| match state {
            0 | 1 => follow(&[1, 2]),
            s if s < last => follow(&[s + 1]),
            _ => follow(&[]),
        };
        let reads = (1..=last).map(|p| u32::from(p == 2)).collect();
        let finals = (0..=last).map(|s| (s == last).then_some(Sequences::NONE)).collect();
        let follows = (0..=last).map(after).collect();
        Automaton::new(
            vec![set("ab"), set("a")],
            reads,
            follows,
            (0..=last).collect(),
            &Sequences::default(),
            finals,
            0,
        )
        .unwrap()
    }

    #[test]
    fn keeps_every_path_that_may_still_be_read() {
        let a = nth_from_the_end(3);
        for text in ["abbb", "aaaa", "babab", "bbbabbb"] {
            assert_eq!(a.run(text).is_some(), text.chars().rev().nth(3) == Some('a'), "{text}");
        }
        assert!(a.run("bbbb").is_none() && a.run("abb").is_none() && a.run("abxb").is_none());
    }

    #[test]
    fn steps_are_two_for_each_live_path_and_character() {
        let a = nth_from_the_end(30);
        let mut steps = 0;
        assert!(a.run_into(&"a".repeat(1000), &mut [], &mut steps));
        // The star's position and the thirty after the `a`, and the `a` itself.
        assert!(steps > 1000 * 60 && steps <= 1000 * 64, "{steps}");
        // Nothing is read once no position is live.
        let mut steps = 0;
        assert!(!a.run_into(&format!("x{}", "a".repeat(1000)), &mut [], &mut steps));
        assert!(steps < 4, "{steps}");
    }

    /// `{x: "é"*} {y: "a"?}`, each capture a slot: by the place of its characters too.
    #[test]
    fn places_count_bytes_and_characters() {
        use Tag::{Close, Open};
        let mut tags = Sequences::default();
        let finals = [&[Open(0), Close(0), Open(1), Close(1)][..], &[Close(0), Open(1), Close(1)], &[Close(1)]];
        let finals = finals.map(|end| Some(tags.of(end))).into();
        let (x, y, both) = (tags.of(&[Open(0)]), tags.of(&[Close(0), Open(1)]), tags.of(&[Open(0), Close(0), Open(1)]));
        let follows = vec![
            Follow { targets: vec![1, 2], crossing: vec![(1, x), (2, both)] },
            Follow { targets: vec![1, 2], crossing: vec![(2, y)] },
            follow(&[]),
        ];
        let a = Automaton::new(vec![set("é"), set("a")], vec![0, 1], follows, vec![0, 1, 2], &tags, finals, 2).unwrap();
        // The fourteen tags of the edges, then of the ends, each sequence's end stored once.
        assert_eq!(a.tags.len(), 1 + 3 + 4);
        let place = |byte, chars| Place { byte, chars };
        let at = |x: Place, y: Place, z: Place| Some(vec![[x, y], [y, z]]);
        assert_eq!(a.run("ééa"), at(place(0, 0), place(4, 2), place(5, 3)));
        assert_eq!(a.run("éé"), at(place(0, 0), place(4, 2), place(4, 2)));
        assert_eq!(a.run(""), at(place(0, 0), place(0, 0), place(0, 0)));
        assert_eq!(a.run("éaa"), None);
    }

    #[test]
    fn an_automaton_names_only_what_is_there() {
        let new = |reads: Vec<u32>, targets: &[u32], tags: u32, slot: u32| {
            let follows = vec![Follow { targets: targets.to_vec(), crossing: vec![(1, tags)] }];
            let mut own = Sequences::default();
            own.before(Tag::Open(slot), Sequences::NONE);
            Automaton::new(vec![set("a")], reads, follows, vec![0, 0], &own, vec![None, None], 1)
        };
        assert!(new(vec![0], &[1], 0, 0).is_some());
        let wrong = [(1, 1, 0, 0), (0, 2, 0, 0), (0, 0, 0, 0), (0, 1, 1, 0), (0, 1, 0, 1)];
        for (class, target, tags, slot) in wrong {
            assert!(new(vec![class], &[target], tags, slot).is_none());
        }
    }

    /// Rows of more than one block of words, beside trying each target.
    #[test]
    fn finds_the_targets_of_a_wide_pattern() {
        let letters: Vec<char> = ('a'..='z').chain('α'..='ω').collect();
        let n = 2888;
        let classes: Vec<Class> = letters.iter().map(|&c| Class::new(vec![(c as u32, c as u32)])).collect();
        let reads: Vec<u32> = (0..n).map(|p| p * 7 % letters.len() as u32).collect();
        let targets: Vec<u32> = (1..=n).filter(|t| t % 5 != 0).collect();
        let lookup = Lookup::new(&classes, &reads, &[follow(&targets)], &vec![0; n as usize + 1]);
        for (i, &c) in letters.iter().enumerate() {
            let mut found = vec![];
            lookup.reading(0, lookup.alphabet.group(c) as usize, |t, _| found.push(t));
            let want: Vec<u32> = targets.iter().copied().filter(|&t| reads[t as usize - 1] == i as u32).collect();
            assert_eq!(found, want, "{c}");
        }
        let mut found = 0;
        lookup.reading(0, lookup.alphabet.group('é') as usize, |_, _| found += 1);
        assert_eq!(found, 0);
    }
}
