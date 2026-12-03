//! Building a pattern's position automaton (Glushkov's, with the capture
//! tags crossed on its edges) and deciding whether it is ambiguous
//! (spec/rules.md §5.5): two different readings of one text are two paths
//! that differ in an edge (a source, a target and the tags crossed) or end
//! with different final tags. The search runs over pairs of states.

use haus::rules::{Automaton, Class, Tag};
use std::collections::{HashMap, HashSet, VecDeque};

type Tags = Vec<Tag>;

/// The first, last and empty readings of a part, while it is built.
#[derive(Debug, Clone, Default)]
pub struct Glu {
    first: Vec<(u32, Tags)>,
    last: Vec<(u32, Tags)>,
    null: Vec<Tags>,
}

/// Adds an entry, merging an identical one; at most two per position are
/// kept (two already make the pattern ambiguous). Entries of one position
/// are adjacent.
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

/// Builds the automaton bottom up, from the combinators below.
pub struct Builder {
    classes: Vec<Class>,
    edges: Vec<Vec<(u32, Tags)>>,
    index: HashMap<(u32, u32), usize>,
    /// Pairs of states joined by two edges with different tags.
    doubles: Vec<(u32, u32)>,
}

impl Builder {
    pub fn new() -> Builder {
        Builder { classes: vec![Class::new(vec![])], edges: vec![vec![]], index: HashMap::new(), doubles: vec![] }
    }

    fn edge(&mut self, src: u32, tgt: u32, tags: Tags) {
        match self.index.get(&(src, tgt)) {
            None => {
                self.index.insert((src, tgt), self.edges[src as usize].len());
                self.edges[src as usize].push((tgt, tags));
            }
            Some(&k) if self.edges[src as usize][k].1 != tags => self.doubles.push((src, tgt)),
            Some(_) => {}
        }
    }

    pub fn empty(&self) -> Glu {
        Glu { null: vec![vec![]], ..Glu::default() }
    }

    pub fn position(&mut self, class: Class) -> Glu {
        let p = self.classes.len() as u32;
        self.classes.push(class);
        self.edges.push(vec![]);
        Glu { first: vec![(p, vec![])], last: vec![(p, vec![])], ..Glu::default() }
    }

    pub fn seq(&mut self, a: Glu, b: Glu) -> Glu {
        for (p, tp) in &a.last {
            for (q, tq) in &b.first {
                self.edge(*p, *q, cat(tp, tq));
            }
        }
        let mut g = Glu { first: a.first, last: b.last, ..Glu::default() };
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
        push_null(&mut a, vec![]);
        a
    }

    /// `p*`: the loop edges; the empty text is read once (no iteration).
    pub fn star(&mut self, a: Glu) -> Glu {
        for (p, tp) in &a.last {
            for (q, tq) in &a.first {
                self.edge(*p, *q, cat(tp, tq));
            }
        }
        Glu { first: a.first, last: a.last, null: vec![vec![]] }
    }

    /// A tag around `a`: a capture, or a use of a named pattern with conditions, at `slot`.
    pub fn wrap(&mut self, a: Glu, slot: u16) -> Glu {
        let (o, c) = ([Tag::Open(slot)], [Tag::Close(slot)]);
        Glu {
            first: a.first.into_iter().map(|(p, t)| (p, cat(&o, &t))).collect(),
            last: a.last.into_iter().map(|(p, t)| (p, cat(&t, &c))).collect(),
            null: a.null.iter().map(|t| cat(&cat(&o, t), &c)).collect(),
        }
    }

    /// The finished automaton, or a text with two readings.
    pub fn finish(mut self, top: Glu, slots: usize) -> Result<Automaton, String> {
        for (q, t) in &top.first {
            self.edge(0, *q, t.clone());
        }
        let mut finals: Vec<Option<Tags>> = vec![None; self.classes.len()];
        let mut double = vec![false; self.classes.len()];
        for (p, t) in top.last {
            match &finals[p as usize] {
                None => finals[p as usize] = Some(t),
                Some(old) => double[p as usize] |= *old != t,
            }
        }
        double[0] = top.null.len() > 1;
        finals[0] = top.null.into_iter().next();
        let auto = Automaton { classes: self.classes, edges: self.edges, finals, slots };
        match ambiguity(&auto, &self.doubles, &double) {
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

fn min(c: &Class) -> u32 {
    c.ranges().iter().map(|r| r.0).min().unwrap_or(0)
}

fn max(c: &Class) -> u32 {
    c.ranges().iter().map(|r| r.1).max().unwrap_or(0)
}

/// The smallest code point in both classes.
fn meet(a: &Class, b: &Class) -> Option<char> {
    let lows = a.ranges().iter().flat_map(|&(x, y)| b.ranges().iter().map(move |&(z, w)| (x.max(z), y.min(w))));
    lows.filter(|(lo, hi)| lo <= hi).map(|(lo, _)| lo).min().and_then(char::from_u32)
}

/// Whether every text the automaton accepts is a tag, `[A-Z][A-Za-z0-9_]*`
/// (§4.3): it doesn't accept the empty text, a first position reads only
/// `A`–`Z`, and every position only `[A-Za-z0-9_]`. Every position lies on
/// an accepted text (its class is never empty), so this is exact.
pub fn accepts_only_tags(auto: &Automaton) -> bool {
    const UPPER: &[(u32, u32)] = &[(65, 90)];
    const WORD: &[(u32, u32)] = &[(48, 57), (65, 90), (95, 95), (97, 122)];
    let within = |p: u32, allowed: &[(u32, u32)]| {
        auto.classes[p as usize].ranges().iter().all(|&(lo, hi)| allowed.iter().any(|&(a, b)| a <= lo && hi <= b))
    };
    auto.finals[0].is_none()
        && auto.edges[0].iter().all(|&(p, _)| within(p, UPPER))
        && (1..auto.classes.len() as u32).all(|p| within(p, WORD))
}

/// Searches, breadth first, the pairs of states one text reaches on two
/// different paths: a text with two readings, if there is one.
fn ambiguity(auto: &Automaton, doubles: &[(u32, u32)], double: &[bool]) -> Option<String> {
    let sorted: Vec<Vec<u32>> = auto
        .edges
        .iter()
        .map(|es| {
            let mut ts: Vec<u32> = es.iter().map(|e| e.0).collect();
            ts.sort_by_key(|&t| min(&auto.classes[t as usize]));
            ts
        })
        .collect();
    let mut parent: HashMap<State, (State, char)> = HashMap::new();
    let mut queue = VecDeque::from([State::One(0)]);
    let mut seen = HashSet::from([State::One(0)]);
    let accepting = |s: State| match s {
        State::One(x) => double[x as usize],
        State::Two(p, q) => auto.finals[p as usize].is_some() && auto.finals[q as usize].is_some(),
    };
    if accepting(State::One(0)) {
        return Some(String::new());
    }
    while let Some(s) = queue.pop_front() {
        for (next, c) in successors(auto, s, &sorted, doubles) {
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

fn successors(auto: &Automaton, s: State, sorted: &[Vec<u32>], doubles: &[(u32, u32)]) -> Vec<(State, char)> {
    let class = |t: u32| &auto.classes[t as usize];
    match s {
        State::One(x) => {
            let es = &sorted[x as usize];
            let ones = es.iter().filter_map(|&t| char::from_u32(min(class(t))).map(|c| (State::One(t), c)));
            let dbl = doubles
                .iter()
                .filter(|d| d.0 == x)
                .filter_map(|&(_, t)| char::from_u32(min(class(t))).map(|c| (State::Two(t, t), c)));
            let tagged: Vec<(bool, u32)> = es.iter().map(|&t| (false, t)).collect();
            let pairs = overlaps(auto, &tagged, |a, b| a.1 != b.1);
            ones.chain(dbl).chain(pairs).collect()
        }
        State::Two(p, q) => {
            let mut tagged: Vec<(bool, u32)> = sorted[p as usize].iter().map(|&t| (false, t)).collect();
            if p == q {
                let same: Vec<(State, char)> = tagged
                    .iter()
                    .filter_map(|&(_, t)| char::from_u32(min(class(t))).map(|c| (State::Two(t, t), c)))
                    .collect();
                return same.into_iter().chain(overlaps(auto, &tagged, |a, b| a.1 != b.1)).collect();
            }
            tagged.extend(sorted[q as usize].iter().map(|&t| (true, t)));
            tagged.sort_by_key(|&(_, t)| min(class(t)));
            overlaps(auto, &tagged, |a, b| a.0 != b.0)
        }
    }
}

/// Pairs of targets (sorted by smallest code point) whose classes share a code point.
fn overlaps(
    auto: &Automaton,
    ts: &[(bool, u32)],
    keep: impl Fn(&(bool, u32), &(bool, u32)) -> bool,
) -> Vec<(State, char)> {
    let class = |t: u32| &auto.classes[t as usize];
    let mut out = vec![];
    for (i, a) in ts.iter().enumerate() {
        for b in &ts[i + 1..] {
            if min(class(b.1)) > max(class(a.1)) {
                break;
            }
            if let Some(c) = keep(a, b).then(|| meet(class(a.1), class(b.1))).flatten() {
                out.push((State::Two(a.1.min(b.1), a.1.max(b.1)), c));
            }
        }
    }
    out
}

fn witness(parent: &HashMap<State, (State, char)>, mut s: State) -> String {
    let mut cs = vec![];
    while let Some(&(prev, c)) = parent.get(&s) {
        cs.push(c);
        s = prev;
    }
    cs.iter().rev().collect()
}
