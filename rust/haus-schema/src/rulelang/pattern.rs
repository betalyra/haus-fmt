//! Building a pattern's position automaton (Glushkov's, with the capture
//! tags crossed on its edges) and deciding whether it is ambiguous
//! (spec/rules.md §5.5): two different readings of one text are two paths
//! that differ in an edge (a source, a target and the tags crossed) or end
//! with different final tags.
//!
//! Loading a use takes O(N + P² + P × R) row operations (§9.6). The
//! combinators build the expansion as a tree (named patterns inlined, counts
//! copied, each copy with its own positions); [`Builder::finish`] normalizes
//! it in one pass (a part without positions becomes its one empty reading,
//! sequences and alternatives are flattened, options and stars around
//! options and stars merge), which leaves O(P + tags) nodes, every one with
//! a position below it; then each node's first positions are found bottom
//! up and the positions that may follow its end top down (§9.6's note, the
//! first part), each a list of at most P positions. A node with two
//! different empty readings is an ambiguity found there; the rest is the
//! pair search ([`pair_search`]).

use haus::rules::{Automaton, Class, Tag};
use std::collections::{HashMap, VecDeque};

type Tags = Vec<Tag>;

/// A part of the expansion while it is built: a node of the
/// [`Builder`]'s tree. Each is used once (a sequence or an alternative
/// may grow in place when it is extended).
#[derive(Debug, Clone, Copy)]
pub struct Glu(u32);

/// A node of the expansion.
#[derive(Debug)]
enum X {
    Eps,
    Pos(u32),
    Seq(Vec<u32>),
    Alt(Vec<u32>),
    Opt(u32),
    Star(u32),
    Tag(u16, u32),
}

/// Builds the expansion bottom up, from the combinators below.
pub struct Builder {
    classes: Vec<Class>,
    xs: Vec<X>,
}

impl Builder {
    pub fn new() -> Builder {
        Builder { classes: vec![Class::new(vec![])], xs: vec![X::Eps] }
    }

    fn node(&mut self, x: X) -> Glu {
        self.xs.push(x);
        Glu(self.xs.len() as u32 - 1)
    }

    pub fn empty(&self) -> Glu {
        Glu(0)
    }

    pub fn position(&mut self, class: Class) -> Glu {
        let p = self.classes.len() as u32;
        self.classes.push(class);
        self.node(X::Pos(p))
    }

    pub fn seq(&mut self, a: Glu, b: Glu) -> Glu {
        if matches!(self.xs[a.0 as usize], X::Eps) {
            return b;
        }
        if matches!(self.xs[b.0 as usize], X::Eps) {
            return a;
        }
        let tail = match &mut self.xs[b.0 as usize] {
            X::Seq(items) => std::mem::take(items),
            _ => vec![b.0],
        };
        match &mut self.xs[a.0 as usize] {
            X::Seq(items) => {
                items.extend(tail);
                a
            }
            _ => self.node(X::Seq([a.0].into_iter().chain(tail).collect())),
        }
    }

    pub fn alt(&mut self, a: Glu, b: Glu) -> Glu {
        let tail = match &mut self.xs[b.0 as usize] {
            X::Alt(items) => std::mem::take(items),
            _ => vec![b.0],
        };
        match &mut self.xs[a.0 as usize] {
            X::Alt(items) => {
                items.extend(tail);
                a
            }
            _ => self.node(X::Alt([a.0].into_iter().chain(tail).collect())),
        }
    }

    pub fn opt(&mut self, a: Glu) -> Glu {
        self.node(X::Opt(a.0))
    }

    /// `p*`: the empty text is read once (no iteration).
    pub fn star(&mut self, a: Glu) -> Glu {
        self.node(X::Star(a.0))
    }

    /// A tag around `a`: a capture, or a use of a named pattern with conditions, at `slot`.
    pub fn wrap(&mut self, a: Glu, slot: u16) -> Glu {
        self.node(X::Tag(slot, a.0))
    }

    /// The finished automaton, or a text with two readings.
    pub fn finish(self, top: Glu, slots: usize) -> Result<Automaton, String> {
        let Builder { classes, xs } = self;
        let mut norm = Normalize { xs: &xs, ns: vec![], conflict: None };
        let root = norm.go(top.0);
        let n = classes.len();
        let mut down = Down {
            ns: &norm.ns,
            edges: vec![vec![]; n],
            finals: vec![None; n],
            mark: vec![0; n],
            mark_tags: vec![vec![]; n],
            stamp: 0,
        };
        down.down(root, &[], Some(&[]));
        let top_node = &norm.ns[root as usize];
        down.edges[0] = top_node.first.clone();
        down.finals[0] = top_node.null.clone();
        let Down { edges, finals, .. } = down;
        // Two edges to one target with different tags (kept both): the witness's place.
        let mut seen = vec![usize::MAX; n];
        let doubles: Vec<(u32, u32)> = edges
            .iter()
            .enumerate()
            .filter_map(|(p, es)| {
                es.iter()
                    .find_map(|&(t, _)| (std::mem::replace(&mut seen[t as usize], p) == p).then_some((p as u32, t)))
            })
            .collect();
        let witness = norm.conflict.map(|at| through(&xs, top.0, at, &classes));
        let auto = Automaton::new(classes, edges, finals, slots);
        match witness.or_else(|| ambiguity(&auto, &doubles)) {
            Some(witness) => Err(witness),
            None => Ok(auto),
        }
    }
}

// ── normalizing, bottom up ───────────────────────────────────

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum K {
    /// A part without positions: its one empty reading.
    Null,
    Pos,
    Seq,
    Alt,
    Opt,
    Star,
    Tag,
}

/// A node of the normalized expansion: its kind, parts, position (`Pos`)
/// or slot (`Tag`), its one empty reading (None when it doesn't read the
/// empty text) and its first positions, each with its one tag sequence from
/// the node's start. A position is in one node's subtree only once, so
/// `first` holds each once.
struct Norm {
    kind: K,
    v: u32,
    kids: Vec<u32>,
    null: Option<Tags>,
    first: Vec<(u32, Tags)>,
}

struct Normalize<'a> {
    xs: &'a [X],
    ns: Vec<Norm>,
    /// The first node of the expansion with two different empty readings
    /// (§9.6): one of them is kept, so that the automaton still reads the
    /// pattern's texts.
    conflict: Option<u32>,
}

fn cat(a: &[Tag], b: &[Tag]) -> Tags {
    a.iter().chain(b).copied().collect()
}

/// `tags` before each entry's.
fn prefix(tags: &[Tag], es: &[(u32, Tags)]) -> Vec<(u32, Tags)> {
    es.iter().map(|(p, t)| (*p, cat(tags, t))).collect()
}

impl Normalize<'_> {
    fn mk(&mut self, kind: K, v: u32, kids: Vec<u32>, null: Option<Tags>, first: Vec<(u32, Tags)>) -> u32 {
        self.ns.push(Norm { kind, v, kids, null, first });
        self.ns.len() as u32 - 1
    }

    fn null(&mut self, tags: Tags) -> u32 {
        self.mk(K::Null, 0, vec![], Some(tags), vec![])
    }

    fn twice(&mut self, at: u32) {
        self.conflict.get_or_insert(at);
    }

    fn opt(&mut self, k: u32, at: u32) -> u32 {
        let kn = &self.ns[k as usize];
        match kn.kind {
            K::Null => {
                if kn.null.as_ref().is_some_and(|s| !s.is_empty()) {
                    self.twice(at);
                }
                k
            }
            K::Opt | K::Star => k,
            _ => {
                let first = kn.first.clone();
                if kn.null.as_ref().is_some_and(|s| !s.is_empty()) {
                    self.twice(at);
                }
                self.mk(K::Opt, 0, vec![k], Some(vec![]), first)
            }
        }
    }

    /// Normalizes the expansion below `x`, finding each node's empty reading and first positions.
    fn go(&mut self, x: u32) -> u32 {
        let xs = self.xs;
        match &xs[x as usize] {
            X::Eps => self.null(vec![]),
            &X::Pos(p) => self.mk(K::Pos, p, vec![], None, vec![(p, vec![])]),
            &X::Tag(slot, body) => {
                let k = self.go(body);
                let (open, close) = (Tag::Open(slot), Tag::Close(slot));
                let kn = &self.ns[k as usize];
                let null = kn.null.as_ref().map(|s| cat(&cat(&[open], s), &[close]));
                if kn.kind == K::Null {
                    return self.mk(K::Null, 0, vec![], null, vec![]);
                }
                let first = prefix(&[open], &kn.first);
                self.mk(K::Tag, u32::from(slot), vec![k], null, first)
            }
            X::Seq(items) => {
                let mut kids: Vec<u32> = vec![];
                let normed: Vec<u32> = items.iter().map(|&i| self.go(i)).collect();
                let mut stack: Vec<u32> = normed.into_iter().rev().collect();
                while let Some(k) = stack.pop() {
                    let kn = &self.ns[k as usize];
                    match kn.kind {
                        K::Seq => stack.extend(kn.kids.iter().rev()),
                        K::Null if kn.null.as_ref().is_some_and(Vec::is_empty) => {}
                        K::Null if kids.last().is_some_and(|&l| self.ns[l as usize].kind == K::Null) => {
                            let last = kids.pop().expect("a last part");
                            let tags = cat(
                                self.ns[last as usize].null.as_deref().unwrap_or_default(),
                                self.ns[k as usize].null.as_deref().unwrap_or_default(),
                            );
                            kids.push(self.null(tags));
                        }
                        _ => kids.push(k),
                    }
                }
                match kids.len() {
                    0 => return self.null(vec![]),
                    1 => return kids[0],
                    _ => {}
                }
                let mut pre: Option<Tags> = Some(vec![]);
                let mut first = vec![];
                for &k in &kids {
                    let kn = &self.ns[k as usize];
                    let before = pre.take().unwrap_or_default();
                    first.extend(kn.first.iter().map(|(p, t)| (*p, cat(&before, t))));
                    match &kn.null {
                        None => break,
                        Some(s) => pre = Some(cat(&before, s)),
                    }
                }
                self.mk(K::Seq, 0, kids, pre, first)
            }
            X::Alt(items) => {
                let mut flat: Vec<u32> = vec![];
                for &i in items {
                    let k = self.go(i);
                    match self.ns[k as usize].kind {
                        K::Alt => flat.extend(self.ns[k as usize].kids.clone()),
                        _ => flat.push(k),
                    }
                }
                let mut empty: Option<u32> = None;
                let mut others = vec![];
                for k in flat {
                    match (self.ns[k as usize].kind, empty) {
                        (K::Null, None) => empty = Some(k),
                        (K::Null, Some(e)) => {
                            if self.ns[k as usize].null != self.ns[e as usize].null {
                                self.twice(x);
                            }
                        }
                        _ => others.push(k),
                    }
                }
                match (others.len(), empty) {
                    (0, Some(e)) => return e,
                    (0, None) => return self.null(vec![]),
                    (1, None) => return others[0],
                    (1, Some(e)) if self.ns[e as usize].null.as_ref().is_some_and(Vec::is_empty) => {
                        return self.opt(others[0], x);
                    }
                    _ => {}
                }
                let kids: Vec<u32> = empty.into_iter().chain(others).collect();
                let mut null: Option<Tags> = None;
                let mut first = vec![];
                let mut two = false;
                for &k in &kids {
                    let kn = &self.ns[k as usize];
                    if let Some(s) = &kn.null {
                        match &null {
                            Some(t) if t != s => two = true,
                            Some(_) => {}
                            None => null = Some(s.clone()),
                        }
                    }
                    first.extend(kn.first.iter().cloned());
                }
                if two {
                    self.twice(x);
                }
                self.mk(K::Alt, 0, kids, null, first)
            }
            &X::Opt(body) => {
                let k = self.go(body);
                self.opt(k, x)
            }
            &X::Star(body) => {
                let mut k = self.go(body);
                let kn = &self.ns[k as usize];
                match kn.kind {
                    K::Null => {
                        if kn.null.as_ref().is_some_and(|s| !s.is_empty()) {
                            self.twice(x);
                        }
                        return self.null(vec![]);
                    }
                    K::Opt | K::Star => k = kn.kids[0],
                    _ => {}
                }
                let kn = &self.ns[k as usize];
                let first = kn.first.clone();
                if kn.null.as_ref().is_some_and(|s| !s.is_empty()) {
                    self.twice(x);
                }
                self.mk(K::Star, 0, vec![k], Some(vec![]), first)
            }
        }
    }
}

// ── the edges, top down ──────────────────────────────────────

struct Down<'a> {
    ns: &'a [Norm],
    edges: Vec<Vec<(u32, Tags)>>,
    finals: Vec<Option<Tags>>,
    /// Per state, the stamp of the union that saw it, and with which tags.
    mark: Vec<u32>,
    mark_tags: Vec<Tags>,
    stamp: u32,
}

impl Down<'_> {
    /// `a` and `b` with each target once; a target in both with different
    /// tags stays twice (two edges to one target, an ambiguity).
    fn union(&mut self, a: &[(u32, Tags)], b: &[(u32, Tags)]) -> Vec<(u32, Tags)> {
        self.stamp += 1;
        for (p, t) in a {
            self.mark[*p as usize] = self.stamp;
            self.mark_tags[*p as usize].clone_from(t);
        }
        let mut out = a.to_vec();
        out.extend(
            b.iter()
                .filter(|(p, t)| self.mark[*p as usize] != self.stamp || self.mark_tags[*p as usize] != *t)
                .cloned(),
        );
        out
    }

    /// Gives each position below `n` its edges, `after`: the positions that
    /// may follow `n`'s end, each with the tags crossed; and `flag`, the tags
    /// crossed to the end of the text (None when the text can't end there).
    fn down(&mut self, n: u32, after: &[(u32, Tags)], flag: Option<&[Tag]>) {
        let ns = self.ns;
        let node = &ns[n as usize];
        match node.kind {
            K::Null => {}
            K::Pos => {
                self.edges[node.v as usize] = after.to_vec();
                self.finals[node.v as usize] = flag.map(<[Tag]>::to_vec);
            }
            K::Seq => {
                let mut aft: Vec<(u32, Tags)> = after.to_vec();
                let mut fl: Option<Tags> = flag.map(<[Tag]>::to_vec);
                for &k in node.kids.iter().rev() {
                    self.down(k, &aft, fl.as_deref());
                    let kn = &ns[k as usize];
                    match &kn.null {
                        None => {
                            aft = kn.first.clone();
                            fl = None;
                        }
                        Some(s) => {
                            let shifted = if s.is_empty() { aft } else { prefix(s, &aft) };
                            aft = self.union(&kn.first, &shifted);
                            fl = fl.map(|f| cat(s, &f));
                        }
                    }
                }
            }
            K::Alt | K::Opt => {
                for &k in &node.kids {
                    self.down(k, after, flag);
                }
            }
            K::Star => {
                let k = node.kids[0];
                let aft = self.union(&ns[k as usize].first, after);
                self.down(k, &aft, flag);
            }
            K::Tag => {
                let close = [Tag::Close(node.v as u16)];
                let fl = flag.map(|f| cat(&close, f));
                self.down(node.kids[0], &prefix(&close, after), fl.as_deref());
            }
        }
    }
}

/// A text of the expansion whose reading passes through `target` reading
/// the empty text there (a node with two empty readings: two readings of
/// that text), each other part read by a shortest text. No such node stands
/// in a star (a star holds no tags), so its reading is one of the pattern's.
fn through(xs: &[X], top: u32, target: u32, classes: &[Class]) -> String {
    fn shortest(xs: &[X], x: u32, classes: &[Class]) -> Vec<char> {
        match &xs[x as usize] {
            X::Eps | X::Opt(_) | X::Star(_) => vec![],
            X::Pos(p) => classes[*p as usize].first().into_iter().collect(),
            X::Tag(_, body) => shortest(xs, *body, classes),
            X::Seq(items) => items.iter().flat_map(|&i| shortest(xs, i, classes)).collect(),
            X::Alt(items) => items.iter().map(|&i| shortest(xs, i, classes)).min_by_key(Vec::len).unwrap_or_default(),
        }
    }
    fn go(xs: &[X], x: u32, target: u32, classes: &[Class]) -> Option<Vec<char>> {
        if x == target {
            return Some(vec![]);
        }
        match &xs[x as usize] {
            X::Eps | X::Pos(_) => None,
            X::Opt(body) | X::Star(body) | X::Tag(_, body) => go(xs, *body, target, classes),
            X::Alt(items) => items.iter().find_map(|&i| go(xs, i, target, classes)),
            X::Seq(items) => items.iter().enumerate().find_map(|(k, &i)| {
                let mid = go(xs, i, target, classes)?;
                let before = items[..k].iter().flat_map(|&j| shortest(xs, j, classes));
                let after = items[k + 1..].iter().flat_map(|&j| shortest(xs, j, classes));
                Some(before.chain(mid).chain(after).collect())
            }),
        }
    }
    go(xs, top, target, classes).unwrap_or_default().into_iter().collect()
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

// ── ambiguity ────────────────────────────────────────────────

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
/// one row per distinct class (the second vector gives each position's),
/// §9.6's note, the second part. The alphabet is cut into classes at the
/// boundaries of the sets' runs: a set's row is the or of its classes'
/// rows, and a class's row the positions whose sets hold it.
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
    // Each set's classes, as spans of class indices: a range lo..=hi is the classes from lo's boundary to hi + 1's.
    let spans: Vec<Vec<std::ops::Range<usize>>> =
        ranges.iter().map(|rs| rs.iter().map(|&(lo, hi)| at(lo)..at(hi + 1)).collect()).collect();
    let classes_of = |c: usize| spans[c].iter().cloned().flatten();
    let mut in_class = Rows::new(bounds.len(), classes.len());
    for (c, m) in members.iter().enumerate() {
        classes_of(c).for_each(|t| m.iter().for_each(|&y| in_class.set(t, y)));
    }
    let mut meets = Rows::new(members.len(), classes.len());
    for c in 0..members.len() {
        for t in classes_of(c) {
            meets.row_mut(c).iter_mut().zip(in_class.row(t)).for_each(|(m, a)| *m |= a);
        }
    }
    (meets, of)
}

/// The shortest way from state `from` to a state where a text may end, each
/// step by its position's smallest code point.
fn to_end(auto: &Automaton, from: u32) -> Vec<char> {
    path(auto, from, |p| auto.finals[p as usize].is_some())
}

/// The shortest way from state `from` to a state `to` holds of, each step by
/// its position's smallest code point.
fn path(auto: &Automaton, from: u32, to: impl Fn(u32) -> bool) -> Vec<char> {
    let mut back: Vec<Option<u32>> = vec![None; auto.classes.len()];
    let mut queue = VecDeque::from([from]);
    back[from as usize] = Some(from);
    while let Some(p) = queue.pop_front() {
        if to(p) {
            let steps = std::iter::successors(Some(p), |&q| back[q as usize]).take_while(|&q| q != from);
            let mut cs: Vec<char> = steps.filter_map(|q| auto.classes[q as usize].first()).collect();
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
/// (§5.5): one state with two edges to one target (with different tags),
/// or else what the pair search finds, the characters of the pairs that
/// lead to its stop, then where two paths meet, the state they step into
/// and on to an end.
fn ambiguity(auto: &Automaton, doubles: &[(u32, u32)]) -> Option<String> {
    if let Some(&(p, t)) = doubles.first() {
        let to_p = path(auto, 0, |q| q == p);
        let tail = auto.classes[t as usize].first().into_iter().chain(to_end(auto, t));
        return Some(to_p.into_iter().chain(tail).collect());
    }
    let n = auto.classes.len();
    let mut targets = Rows::new(n, n);
    for (p, es) in auto.edges.iter().enumerate() {
        es.iter().for_each(|&(t, _)| targets.set(p, t));
    }
    let (meets, of) = meet_rows(&auto.classes);
    let finals: Vec<bool> = auto.finals.iter().map(Option::is_some).collect();
    let stop = pair_search(&targets, &meets, &of, &finals)?;
    let steps = std::iter::successors(Some(stop.at), |&k| Some(stop.pairs[k].2).filter(|&f| f != usize::MAX));
    let mut cs: Vec<char> = steps
        .filter(|&k| stop.pairs[k].2 != usize::MAX)
        .filter_map(|k| auto.classes[stop.pairs[k].0 as usize].meet(&auto.classes[stop.pairs[k].1 as usize]))
        .collect();
    cs.reverse();
    if let Some(t) = stop.meet {
        cs.extend(auto.classes[t as usize].first().into_iter().chain(to_end(auto, t)));
    }
    Some(cs.into_iter().collect())
}

/// Where [`pair_search`] stopped: the pairs found in order, `(x, y)` each
/// with the index of the pair it was found from (`usize::MAX` for the
/// first), the pair it stopped at, and the state two paths step into there
/// (None: both states of the pair may end the text).
struct Stop {
    pairs: Vec<(u32, u32, usize)>,
    at: usize,
    meet: Option<u32>,
}

/// The pair search of §9.6's note (the third part), on rows of bits:
/// `targets` has the row T(s) of each state s (0 the start, then the
/// positions), `meets` at row `of[x]` the positions whose sets meet position
/// x's, `finals` whether each state may end the text. None when no text has
/// two readings; else where it stopped: two different states reached by
/// one text step into one state (two paths meet), or both may end it.
///
/// From each pair (p, q), started at (start, start) and searched breadth
/// first, the new pairs are (x, y) for x in T(p) and y in T(q) ∧ meets(x);
/// a pair of one state twice is one path so far. The pairs found from
/// (p, q) through x don't depend on p, so the rows `taken[q]` (the x
/// already taken for q) and `seen[x]` (the y already paired with x) make
/// each (x, q) row taken once and each pair found once: at most 2(P + 1)²
/// row operations. The only stop that depends on p, x = y with p ≠ q, is
/// the test T(p) ∧ T(q), made for every pair. Every position reads some
/// character and reaches the end, so stopping where two paths meet is
/// exact.
///
/// This function is the whole search: the Lean model proves the method
/// (spec/lean, Proofs/MaskedSearch.lean), and a change to it changes only
/// this function.
fn pair_search(targets: &Rows, meets: &Rows, of: &[usize], finals: &[bool]) -> Option<Stop> {
    let (n, words) = (finals.len(), targets.words);
    // Each row's words from the first to the last that isn't 0: an and of rows looks at those only.
    let span = |r: &Rows, i: usize| {
        let row = r.row(i);
        row.iter().position(|&w| w != 0).map_or(0..0, |lo| lo..row.iter().rposition(|&w| w != 0).unwrap_or(lo) + 1)
    };
    let tspan: Vec<std::ops::Range<usize>> = (0..n).map(|s| span(targets, s)).collect();
    let mspan: Vec<std::ops::Range<usize>> = (0..meets.bits.len() / words.max(1)).map(|c| span(meets, c)).collect();
    let mut taken = vec![0u64; n * words];
    let mut seen = vec![0u64; n * words];
    let mut pairs: Vec<(u32, u32, usize)> = vec![(0, 0, usize::MAX)];
    let mut i = 0;
    while i < pairs.len() {
        let (p, q, _) = pairs[i];
        let (tp, tq) = (targets.row(p as usize), targets.row(q as usize));
        let (sp, sq) = (&tspan[p as usize], &tspan[q as usize]);
        if p != q
            && let Some(w) = (sp.start.max(sq.start)..sp.end.min(sq.end)).find(|&w| tp[w] & tq[w] != 0)
        {
            let meet = (w * 64) as u32 + (tp[w] & tq[w]).trailing_zeros();
            return Some(Stop { pairs, at: i, meet: Some(meet) }); // two paths meet
        }
        for w in sp.clone() {
            let k = q as usize * words + w;
            let mut xs = tp[w] & !taken[k];
            taken[k] |= xs;
            while xs != 0 {
                let x = (w * 64) as u32 + xs.trailing_zeros();
                xs &= xs - 1;
                let c = of[x as usize];
                let m = meets.row(c);
                for v in mspan[c].start.max(sq.start)..mspan[c].end.min(sq.end) {
                    let sx = x as usize * words + v;
                    let mut ys = tq[v] & m[v] & !seen[sx];
                    while ys != 0 {
                        let y = (v * 64) as u32 + ys.trailing_zeros();
                        ys &= ys - 1;
                        seen[sx] |= 1 << (y % 64);
                        seen[y as usize * words + x as usize / 64] |= 1 << (x % 64);
                        pairs.push((x, y, i));
                        if x != y && finals[x as usize] && finals[y as usize] {
                            let at = pairs.len() - 1;
                            return Some(Stop { pairs, at, meet: None }); // both may end
                        }
                    }
                }
            }
        }
        i += 1;
    }
    None
}
