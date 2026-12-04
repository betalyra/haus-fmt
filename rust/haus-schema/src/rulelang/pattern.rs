//! Building a pattern's position automaton (Glushkov's, with the capture
//! tags crossed on its edges) and deciding whether it is ambiguous
//! (spec/rules.md §5.5): two different readings of one text are two paths
//! that differ in an edge (a source, a target and the tags crossed) or end
//! with different final tags. The search runs over pairs of states.

use haus::rules::{Automaton, Class, Tag};
use std::collections::{HashMap, VecDeque};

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

/// The smallest code point of a class.
fn min(c: &Class) -> Option<char> {
    c.ranges().iter().map(|r| r.0).min().and_then(char::from_u32)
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

/// Rows of bits over the states, 64 to a word.
struct Rows {
    words: usize,
    bits: Vec<u64>,
}

impl Rows {
    fn new(count: usize, n: usize) -> Rows {
        let words = n.div_ceil(64);
        Rows { words, bits: vec![0; count * words] }
    }

    fn set(&mut self, row: usize, i: u32) {
        self.bits[row * self.words + i as usize / 64] |= 1 << (i % 64);
    }

    fn row(&self, row: usize) -> &[u64] {
        &self.bits[row * self.words..(row + 1) * self.words]
    }

    fn row_mut(&mut self, row: usize) -> &mut [u64] {
        &mut self.bits[row * self.words..(row + 1) * self.words]
    }
}

/// For each position, the row of the positions whose classes meet its own:
/// one row per distinct class (the second vector gives each position's).
/// Built from the alphabet cut into atoms at the boundaries of the classes:
/// a class's row is the union of its atoms' rows, and an atom's row the
/// positions whose classes hold it.
fn meet_rows(classes: &[Class]) -> (Rows, Vec<usize>) {
    let mut ids: HashMap<&[(u32, u32)], usize> = HashMap::new();
    let mut members: Vec<Vec<u32>> = vec![];
    let mut of = vec![0; classes.len()];
    for (x, c) in classes.iter().enumerate().skip(1) {
        let id = *ids.entry(c.ranges()).or_insert_with(|| {
            members.push(vec![]);
            members.len() - 1
        });
        members[id].push(x as u32);
        of[x] = id;
    }
    let ranges: Vec<&[(u32, u32)]> = members.iter().map(|m| classes[m[0] as usize].ranges()).collect();
    let mut bounds: Vec<u32> = ranges.iter().flat_map(|rs| rs.iter().flat_map(|&(lo, hi)| [lo, hi + 1])).collect();
    bounds.sort_unstable();
    bounds.dedup();
    let at = |b: u32| bounds.binary_search(&b).unwrap_or_default(); // every end is a boundary
    // Each class's atoms, as spans of atom indices: a range lo..=hi is the atoms from lo's boundary to hi + 1's.
    let spans: Vec<Vec<std::ops::Range<usize>>> =
        ranges.iter().map(|rs| rs.iter().map(|&(lo, hi)| at(lo)..at(hi + 1)).collect()).collect();
    let atoms_of = |c: usize| spans[c].iter().cloned().flatten();
    let mut atoms = Rows::new(bounds.len(), classes.len());
    for (c, m) in members.iter().enumerate() {
        atoms_of(c).for_each(|t| m.iter().for_each(|&y| atoms.set(t, y)));
    }
    let mut meets = Rows::new(members.len(), classes.len());
    for c in 0..members.len() {
        for t in atoms_of(c) {
            meets.row_mut(c).iter_mut().zip(atoms.row(t)).for_each(|(m, a)| *m |= a);
        }
    }
    (meets, of)
}

/// The shortest way from state `from` to a state where a text may end, each
/// step by its position's smallest code point.
fn to_end(auto: &Automaton, from: u32) -> Vec<char> {
    let mut back: Vec<Option<u32>> = vec![None; auto.classes.len()];
    let mut queue = VecDeque::from([from]);
    back[from as usize] = Some(from);
    while let Some(p) = queue.pop_front() {
        if auto.finals[p as usize].is_some() {
            let path = std::iter::successors(Some(p), |&q| back[q as usize]).take_while(|&q| q != from);
            let mut cs: Vec<char> = path.filter_map(|q| min(&auto.classes[q as usize])).collect();
            cs.reverse();
            return cs;
        }
        for &(t, _) in &auto.edges[p as usize] {
            if back[t as usize].is_none() {
                back[t as usize] = Some(p);
                queue.push_back(t);
            }
        }
    }
    vec![] // not reached: every position lies on a text the pattern accepts
}

/// A text with two different paths through the automaton, if there is one
/// (§5.5, by the method of §9.6's note). Searches the unordered pairs of
/// states one text reaches, breadth first from the start with itself, each
/// pair once: from `(p, q)`, the pairs `(x, y)` for each target `x` of `p`
/// and each `y` in `targets(q) ∧ meets(x)`, 64 positions to a word. It ends
/// at the first ambiguity: a pair of different states leading into one
/// state, or both of them where a text may end; one state with two edges to
/// one target (with different tags), or two ways to end.
fn ambiguity(auto: &Automaton, doubles: &[(u32, u32)], double: &[bool]) -> Option<String> {
    let n = auto.classes.len();
    let lists: Vec<Vec<u32>> = auto.edges.iter().map(|es| es.iter().map(|e| e.0).collect()).collect();
    let mut targets = Rows::new(n, n);
    lists.iter().enumerate().for_each(|(p, ts)| ts.iter().for_each(|&t| targets.set(p, t)));
    // Per state, the words of its row that aren't 0, first to last.
    let spans: Vec<std::ops::Range<usize>> = (0..n)
        .map(|p| {
            let row = targets.row(p);
            let lo = row.iter().position(|&w| w != 0).unwrap_or(0);
            lo..row.iter().rposition(|&w| w != 0).map_or(0, |hi| hi + 1)
        })
        .collect();
    let mut twice: Vec<Option<u32>> = vec![None; n];
    doubles.iter().for_each(|&(p, t)| twice[p as usize] = Some(t));
    let (meets, of) = meet_rows(&auto.classes);

    // The pairs found in order, `(x, y)` with x ≤ y, each with the index of the pair it was found from.
    let mut pairs: Vec<(u32, u32, usize)> = vec![(0, 0, usize::MAX)];
    let mut seen = vec![false; n * n];
    seen[0] = true;
    let text = |pairs: &[(u32, u32, usize)], i: usize, then: Option<u32>| -> String {
        let path = std::iter::successors(Some(i), |&k| Some(pairs[k].2).filter(|&f| f != usize::MAX));
        let mut cs: Vec<char> = path
            .filter(|&k| pairs[k].2 != usize::MAX)
            .filter_map(|k| meet(&auto.classes[pairs[k].0 as usize], &auto.classes[pairs[k].1 as usize]))
            .collect();
        cs.reverse();
        if let Some(t) = then {
            cs.extend(min(&auto.classes[t as usize]).into_iter().chain(to_end(auto, t)));
        }
        cs.into_iter().collect()
    };
    // A text with two readings, if the pair (x, y) at index i shows one.
    let ends = |pairs: &[(u32, u32, usize)], i: usize, x: u32, y: u32| -> Option<String> {
        let (fx, fy) = (auto.finals[x as usize].is_some(), auto.finals[y as usize].is_some());
        match (x == y, twice[x as usize]) {
            (false, _) => (fx && fy).then(|| text(pairs, i, None)),
            (true, _) if double[x as usize] => Some(text(pairs, i, None)),
            (true, Some(t)) => Some(text(pairs, i, Some(t))),
            (true, None) => None,
        }
    };
    if let Some(w) = ends(&pairs, 0, 0, 0) {
        return Some(w);
    }
    let mut i = 0;
    while i < pairs.len() {
        let (p, q, _) = pairs[i];
        // x runs over the shorter list of targets, y over the other state's row.
        let (s, t) = match lists[p as usize].len() <= lists[q as usize].len() {
            true => (p as usize, q as usize),
            false => (q as usize, p as usize),
        };
        let row = targets.row(t);
        for &x in &lists[s] {
            let m = meets.row(of[x as usize]);
            for w in spans[t].clone() {
                let mut bits = row[w] & m[w];
                while bits != 0 {
                    let y = (w * 64) as u32 + bits.trailing_zeros();
                    bits &= bits - 1;
                    if x == y && p != q {
                        return Some(text(&pairs, i, Some(x)));
                    }
                    let (a, b) = (x.min(y), x.max(y));
                    let k = a as usize * n + b as usize;
                    if seen[k] {
                        continue;
                    }
                    seen[k] = true;
                    pairs.push((a, b, i));
                    if let Some(found) = ends(&pairs, pairs.len() - 1, a, b) {
                        return Some(found);
                    }
                }
            }
        }
        i += 1;
    }
    None
}
