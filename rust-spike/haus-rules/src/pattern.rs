//! The pattern engine: the position (Glushkov) automaton with capture tags on
//! its edges, the path-based ambiguity check, and one-pass matching.
//!
//! State 0 is the start; positions are 1..=n. An edge is identified by its
//! source, target and tag sequence (draft, Compiling step 6): two ways between
//! the same states with the same tags are one edge, with different tags two.
//! This holds for the empty text too: `("" | "")` reads it once; `p*` reads it once.

use std::collections::{HashMap, VecDeque};

use crate::ast::ClassName;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tag {
    Open(u16),
    Close(u16),
}

pub type Tags = Vec<Tag>;

/// A set of code points: an ASCII bitmap and ranges for the rest.
#[derive(Clone, Debug)]
pub struct Class {
    ascii: u128,
    ranges: Vec<(u32, u32)>,
}

impl Class {
    pub fn from_ranges(ranges: Vec<(u32, u32)>) -> Class {
        let ascii = ranges.iter().fold(0u128, |m, &(lo, hi)| (lo..=hi.min(127)).fold(m, |m, c| m | 1 << c));
        Class { ascii, ranges }
    }

    pub fn named(c: ClassName) -> Class {
        let (d, u, l) = ((48, 57), (65, 90), (97, 122));
        Class::from_ranges(match c {
            ClassName::Digit => vec![d],
            ClassName::Upper => vec![u],
            ClassName::Lower => vec![l],
            ClassName::Alpha => vec![u, l],
            ClassName::Alnum => vec![d, u, l],
        })
    }

    pub fn ranges(&self) -> &[(u32, u32)] {
        &self.ranges
    }

    pub fn digits_only(&self) -> bool {
        self.ranges.iter().all(|&(lo, hi)| (48..=57).contains(&lo) && (48..=57).contains(&hi))
    }

    #[inline]
    pub fn contains(&self, c: char) -> bool {
        let c = c as u32;
        if c < 128 { self.ascii >> c & 1 == 1 } else { self.ranges.iter().any(|&(lo, hi)| lo <= c && c <= hi) }
    }

    fn min(&self) -> u32 {
        self.ranges.iter().map(|r| r.0).min().unwrap_or(0)
    }

    fn max(&self) -> u32 {
        self.ranges.iter().map(|r| r.1).max().unwrap_or(0)
    }

    /// The smallest code point in both classes.
    fn meet(&self, other: &Class) -> Option<char> {
        let lows = self.ranges.iter().flat_map(|&(a, b)| other.ranges.iter().map(move |&(c, d)| (a.max(c), b.min(d))));
        lows.filter(|(lo, hi)| lo <= hi).map(|(lo, _)| lo).min().and_then(char::from_u32)
    }
}

/// The first, last and empty readings of a sub-pattern, during construction.
#[derive(Clone, Debug, Default)]
pub struct Glu {
    first: Vec<(u32, Tags)>,
    last: Vec<(u32, Tags)>,
    null: Vec<Tags>,
}

/// Adds an entry, merging an identical one; at most two per position are kept
/// (two already make the pattern ambiguous). Entries of one position are adjacent.
fn push_entry(list: &mut Vec<(u32, Tags)>, pos: u32, tags: Tags) {
    let same = list.iter().rev().take_while(|(p, _)| *p == pos);
    let (mut count, mut found) = (0, false);
    for (_, t) in same {
        count += 1;
        found |= *t == tags;
    }
    if !found && count < 2 {
        list.push((pos, tags));
    }
}

fn push_null(g: &mut Glu, tags: Tags) {
    if !g.null.contains(&tags) && g.null.len() < 2 {
        g.null.push(tags);
    }
}

fn cat(a: &[Tag], b: &[Tag]) -> Tags {
    a.iter().chain(b).copied().collect()
}

/// Builds the automaton bottom-up from the combinators below.
#[derive(Default)]
pub struct Builder {
    classes: Vec<Class>,
    out: Vec<Vec<(u32, Tags)>>,
    index: HashMap<(u32, u32), usize>,
    doubles: Vec<(u32, u32)>,
}

impl Builder {
    pub fn new() -> Builder {
        Builder { classes: vec![Class::from_ranges(vec![])], out: vec![Vec::new()], ..Default::default() }
    }

    fn edge(&mut self, src: u32, tgt: u32, tags: Tags) {
        match self.index.get(&(src, tgt)) {
            None => {
                self.index.insert((src, tgt), self.out[src as usize].len());
                self.out[src as usize].push((tgt, tags));
            }
            Some(&k) if self.out[src as usize][k].1 != tags => self.doubles.push((src, tgt)),
            Some(_) => {}
        }
    }

    pub fn empty(&self) -> Glu {
        Glu { null: vec![Vec::new()], ..Default::default() }
    }

    pub fn position(&mut self, class: Class) -> Glu {
        let p = self.classes.len() as u32;
        self.classes.push(class);
        self.out.push(Vec::new());
        Glu { first: vec![(p, Vec::new())], last: vec![(p, Vec::new())], ..Default::default() }
    }

    pub fn seq(&mut self, a: Glu, b: Glu) -> Glu {
        for (p, tp) in &a.last {
            for (q, tq) in &b.first {
                self.edge(*p, *q, cat(tp, tq));
            }
        }
        let mut g = Glu { first: a.first, last: b.last, ..Default::default() };
        for (q, tq) in &b.first {
            for tn in &a.null {
                push_entry(&mut g.first, *q, cat(tn, tq));
            }
        }
        for (p, tp) in &a.last {
            for tn in &b.null {
                push_entry(&mut g.last, *p, cat(tp, tn));
            }
        }
        for x in &a.null {
            for y in &b.null {
                push_null(&mut g, cat(x, y));
            }
        }
        g
    }

    pub fn alt(&mut self, mut a: Glu, b: Glu) -> Glu {
        a.first.extend(b.first);
        a.last.extend(b.last);
        for t in b.null {
            push_null(&mut a, t);
        }
        a
    }

    pub fn opt(&mut self, mut a: Glu) -> Glu {
        push_null(&mut a, Vec::new());
        a
    }

    /// `p*`: the loop edges; the empty text is read once (no iteration).
    pub fn star(&mut self, a: Glu) -> Glu {
        for (p, tp) in &a.last {
            for (q, tq) in &a.first {
                self.edge(*p, *q, cat(tp, tq));
            }
        }
        Glu { first: a.first, last: a.last, null: vec![Vec::new()] }
    }

    pub fn wrap(&mut self, a: Glu, slot: u16) -> Glu {
        let (o, c) = ([Tag::Open(slot)], [Tag::Close(slot)]);
        Glu {
            first: a.first.into_iter().map(|(p, t)| (p, cat(&o, &t))).collect(),
            last: a.last.into_iter().map(|(p, t)| (p, cat(&t, &c))).collect(),
            null: a.null.iter().map(|t| cat(&cat(&o, t), &c)).collect(),
        }
    }

    /// The finished automaton, or a text with two readings.
    pub fn finish(mut self, top: Glu, slots: u16) -> Result<Automaton, String> {
        for (q, t) in &top.first {
            self.edge(0, *q, t.clone());
        }
        let mut fin: Vec<Option<Tags>> = vec![None; self.classes.len()];
        let mut fin_double = vec![false; self.classes.len()];
        for (p, t) in top.last {
            match &fin[p as usize] {
                None => fin[p as usize] = Some(t),
                Some(old) => fin_double[p as usize] |= *old != t,
            }
        }
        fin_double[0] = top.null.len() > 1;
        fin[0] = top.null.into_iter().next();
        let auto = Automaton { classes: self.classes, out: self.out, fin, slots: slots as usize };
        match auto.ambiguity(&self.doubles, &fin_double) {
            Some(witness) => Err(witness),
            None => Ok(auto),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
enum State {
    One(u32),
    Two(u32, u32),
}

/// The position automaton of an unambiguous pattern.
#[derive(Debug)]
pub struct Automaton {
    classes: Vec<Class>,
    out: Vec<Vec<(u32, Tags)>>,
    fin: Vec<Option<Tags>>,
    pub slots: usize,
}

pub const NONE: usize = usize::MAX;

impl Automaton {
    pub fn positions(&self) -> usize {
        self.classes.len() - 1
    }

    /// Whether every text it accepts is a tag, `[A-Z][A-Za-z0-9_]*` (§4.3): it
    /// doesn't accept the empty text, a first position reads only `A`–`Z`, and
    /// every position only `[A-Za-z0-9_]`. Every position lies on an accepted
    /// text (its set is never empty), so this is exact.
    pub fn accepts_only_tags(&self) -> bool {
        const UPPER: &[(u32, u32)] = &[(65, 90)];
        const WORD: &[(u32, u32)] = &[(48, 57), (65, 90), (95, 95), (97, 122)];
        let within = |p: u32, allowed: &[(u32, u32)]| {
            self.classes[p as usize].ranges.iter().all(|&(lo, hi)| allowed.iter().any(|&(a, b)| a <= lo && hi <= b))
        };
        self.fin[0].is_none()
            && self.out[0].iter().all(|&(p, _)| within(p, UPPER))
            && (1..self.classes.len() as u32).all(|p| within(p, WORD))
    }

    /// Searches the pairs of states one text reaches on two different paths
    /// (breadth first); a text that has two readings, if there is one.
    fn ambiguity(&self, doubles: &[(u32, u32)], fin_double: &[bool]) -> Option<String> {
        let sorted: Vec<Vec<u32>> = self.out.iter().map(|es| self.by_min(es.iter().map(|e| e.0).collect())).collect();
        let mut parent: HashMap<State, (State, char)> = HashMap::new();
        let mut queue = VecDeque::from([State::One(0)]);
        let mut seen = std::collections::HashSet::from([State::One(0)]);
        let accepting = |s: State| match s {
            State::One(x) => fin_double[x as usize],
            State::Two(p, q) => self.fin[p as usize].is_some() && self.fin[q as usize].is_some(),
        };
        if accepting(State::One(0)) {
            return Some(String::new());
        }
        while let Some(s) = queue.pop_front() {
            for (next, c) in self.successors(s, &sorted, doubles) {
                if !seen.insert(next) {
                    continue;
                }
                parent.insert(next, (s, c));
                if accepting(next) {
                    return Some(witness(&parent, next));
                }
                queue.push_back(next);
            }
        }
        None
    }

    fn by_min(&self, mut ts: Vec<u32>) -> Vec<u32> {
        ts.sort_by_key(|&t| self.classes[t as usize].min());
        ts
    }

    fn successors(&self, s: State, sorted: &[Vec<u32>], doubles: &[(u32, u32)]) -> Vec<(State, char)> {
        let class = |t: u32| &self.classes[t as usize];
        match s {
            State::One(x) => {
                let es = &sorted[x as usize];
                let ones = es.iter().filter_map(|&t| char::from_u32(class(t).min()).map(|c| (State::One(t), c)));
                let dbl = doubles
                    .iter()
                    .filter(|d| d.0 == x)
                    .filter_map(|&(_, t)| char::from_u32(class(t).min()).map(|c| (State::Two(t, t), c)));
                let tagged: Vec<(bool, u32)> = es.iter().map(|&t| (false, t)).collect();
                let pairs = self.overlaps(&tagged, |a, b| a.1 != b.1);
                ones.chain(dbl).chain(pairs).collect()
            }
            State::Two(p, q) => {
                let mut tagged: Vec<(bool, u32)> = sorted[p as usize].iter().map(|&t| (false, t)).collect();
                if p == q {
                    let same = tagged
                        .iter()
                        .filter_map(|&(_, t)| char::from_u32(class(t).min()).map(|c| (State::Two(t, t), c)));
                    let same: Vec<_> = same.collect();
                    return same.into_iter().chain(self.overlaps(&tagged, |a, b| a.1 != b.1)).collect();
                }
                tagged.extend(sorted[q as usize].iter().map(|&t| (true, t)));
                tagged.sort_by_key(|&(_, t)| class(t).min());
                self.overlaps(&tagged, |a, b| a.0 != b.0)
            }
        }
    }

    /// Pairs of targets (sorted by smallest code point) whose classes share a code point.
    fn overlaps(&self, ts: &[(bool, u32)], keep: impl Fn(&(bool, u32), &(bool, u32)) -> bool) -> Vec<(State, char)> {
        let class = |t: u32| &self.classes[t as usize];
        let mut out = Vec::new();
        for (i, a) in ts.iter().enumerate() {
            for b in &ts[i + 1..] {
                if class(b.1).min() > class(a.1).max() {
                    break;
                }
                if let Some(c) = keep(a, b).then(|| class(a.1).meet(class(b.1))).flatten() {
                    out.push((State::Two(a.1.min(b.1), a.1.max(b.1)), c));
                }
            }
        }
        out
    }

    /// Runs the automaton over `text`: the capture offsets (bytes; [`NONE`] where
    /// a capture took no part) of the one accepting path, or `None`.
    pub fn run(&self, text: &str) -> Option<Vec<usize>> {
        SCRATCH.with_borrow_mut(|s| self.run_in(text, s))
    }

    fn run_in(&self, text: &str, s: &mut Scratch) -> Option<Vec<usize>> {
        // The live positions, and beside them their capture offsets (k per thread).
        let k = 2 * self.slots;
        s.live.clear();
        s.live.push(0);
        s.caps.clear();
        s.caps.resize(k, NONE);
        if s.stamp.len() < self.classes.len() {
            s.stamp.resize(self.classes.len(), 0);
        }
        for (at, ch) in text.char_indices() {
            s.step += 1;
            s.next_live.clear();
            s.next_caps.clear();
            for (j, &src) in s.live.iter().enumerate() {
                for (tgt, tags) in &self.out[src as usize] {
                    let t = *tgt as usize;
                    if s.stamp[t] == s.step || !self.classes[t].contains(ch) {
                        continue; // a second path into a position: impossible when unambiguous
                    }
                    s.stamp[t] = s.step;
                    s.next_live.push(*tgt);
                    s.next_caps.extend_from_slice(&s.caps[j * k..(j + 1) * k]);
                    let base = s.next_caps.len() - k;
                    apply(&mut s.next_caps[base..], tags, at);
                }
            }
            if s.next_live.is_empty() {
                return None;
            }
            std::mem::swap(&mut s.live, &mut s.next_live);
            std::mem::swap(&mut s.caps, &mut s.next_caps);
        }
        s.live.iter().enumerate().find_map(|(j, &p)| {
            self.fin[p as usize].as_ref().map(|tags| {
                let mut c = s.caps[j * k..(j + 1) * k].to_vec();
                apply(&mut c, tags, text.len());
                c
            })
        })
    }
}

/// Buffers reused between runs: the live threads and a stamp per position
/// (stamps grow across runs, so they never need clearing).
#[derive(Default)]
struct Scratch {
    live: Vec<u32>,
    caps: Vec<usize>,
    next_live: Vec<u32>,
    next_caps: Vec<usize>,
    stamp: Vec<u64>,
    step: u64,
}

thread_local! {
    static SCRATCH: std::cell::RefCell<Scratch> = std::cell::RefCell::default();
}

fn apply(caps: &mut [usize], tags: &[Tag], at: usize) {
    for t in tags {
        match *t {
            Tag::Open(s) => caps[2 * s as usize] = at,
            Tag::Close(s) => caps[2 * s as usize + 1] = at,
        }
    }
}

fn witness(parent: &HashMap<State, (State, char)>, mut s: State) -> String {
    let mut cs = Vec::new();
    while let Some(&(prev, c)) = parent.get(&s) {
        cs.push(c);
        s = prev;
    }
    cs.iter().rev().collect()
}
