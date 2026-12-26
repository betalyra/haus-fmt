//! From a pattern to its position automaton (Glushkov's, with the capture
//! tags crossed on its edges), whether it is ambiguous (spec/rules.md §5.5),
//! and its width (§7.5).
//!
//! An [`Expansion`] is the pattern with named patterns inlined and counts
//! copied. [`Expansion::automaton`] takes `O(N + P² + P × R)` row operations
//! (§9.6), in three parts. Bottom up, each node of the expansion gets its one
//! empty reading and the positions it may begin with, and nodes without
//! positions are left out, which leaves `O(P + tags)` ([`Tree`]). Top down,
//! each gets the positions that may follow its end: the edges ([`Edges`]). Then
//! [`pair_search`] looks for a text with two readings, and leaves behind
//! which positions some text reaches together, the co-live graph, whose
//! degeneracy gives the width.
//!
//! Every part is a loop over a list: a pattern can stand for one nested as
//! deep as the load cost allows, through any number of named patterns.

use crate::cost::{Budget, Over};
use haus::rules::{Alphabet, Automaton, Class, Follow, Sequences, Tag};
use std::collections::{HashMap, VecDeque};

/// Why a pattern has no automaton.
#[derive(Debug)]
pub enum Refused {
    /// It is ambiguous: a text with two readings.
    Ambiguous(String),
    Over(Over),
}

impl From<Over> for Refused {
    fn from(over: Over) -> Refused {
        Refused::Over(over)
    }
}

/// A node of an expansion, which comes after the nodes inside it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum X {
    /// The empty text.
    Empty,
    /// One character of the class.
    Class(u32),
    /// So many parts, one after the other.
    Seq(u32),
    /// One of so many parts.
    Alt(u32),
    Opt,
    Star,
    /// A capture, or a use of a named pattern with conditions.
    Tag,
}

/// A pattern, expanded (§5.5). The nodes inside a node stand before it, in
/// one run of the list, so that the whole ends at the last, and a copy of a
/// part is a copy of its run. Its positions and its tags are numbered in the
/// order in which they stand there: a tag's number is its slot.
#[derive(Debug, Clone, Default)]
pub struct Expansion {
    nodes: Vec<X>,
    /// Per node, where its run starts.
    first: Vec<u32>,
    tags: u32,
}

impl Expansion {
    fn push(&mut self, x: X, first: usize) {
        self.nodes.push(x);
        self.first.push(first as u32);
    }

    /// Where the next part will start.
    pub fn end(&self) -> usize {
        self.nodes.len()
    }

    /// How many slots its tags have.
    pub fn slots(&self) -> u32 {
        self.tags
    }

    /// The empty text.
    pub fn empty(&mut self) {
        self.push(X::Empty, self.end());
    }

    /// One character of the class `class`, by its number.
    pub fn class(&mut self, class: u32) {
        self.push(X::Class(class), self.end());
    }

    /// The last `n` parts, from `start` on, one after the other.
    pub fn seq(&mut self, n: usize, start: usize) {
        match n {
            0 => self.empty(),
            1 => {}
            _ => self.push(X::Seq(n as u32), start),
        }
    }

    /// One of the last `n` parts, from `start` on.
    pub fn alt(&mut self, n: usize, start: usize) {
        self.push(X::Alt(n as u32), start);
    }

    /// The part from `start` on, or the empty text.
    pub fn opt(&mut self, start: usize) {
        self.push(X::Opt, start);
    }

    pub fn star(&mut self, start: usize) {
        self.push(X::Star, start);
    }

    /// A tag around the part from `start` on: its slot.
    pub fn tag(&mut self, start: usize) -> u32 {
        self.push(X::Tag, start);
        self.tags += 1;
        self.tags - 1
    }

    /// Another pattern's expansion as the next part; its tags are numbered from [`Expansion::slots`] on.
    pub fn append(&mut self, other: &Expansion) {
        let at = self.end() as u32;
        self.nodes.extend_from_slice(&other.nodes);
        self.first.extend(other.first.iter().map(|f| f + at));
        self.tags += other.tags;
    }

    /// The part from `start` on, which has no tags, `least` times and then up
    /// to `most` times, or any number of times (§5.5): `p … p (p (p …)?)?` or `p … p p*`.
    pub fn repeat(&mut self, start: usize, least: u64, most: Option<u64>, budget: &Budget) -> Result<(), Over> {
        let size = self.end() - start;
        let read = self.nodes[start..].iter().position(|x| matches!(x, X::Class(_)));
        budget.step(read.unwrap_or(size))?;
        if most == Some(0) || read.is_none() {
            // Nothing but the empty text, however often.
            self.nodes.truncate(start);
            self.first.truncate(start);
            self.empty();
            return Ok(());
        }
        // One copy is there.
        let copies = most.unwrap_or(least.saturating_add(1));
        budget.step((copies as usize - 1) * (size + 1))?;
        for _ in 1..copies {
            for i in start..start + size {
                let shift = self.end() - i;
                self.push(self.nodes[i], self.first[i] as usize + shift);
            }
        }
        let options = match most {
            None => {
                self.star(start + least as usize * size);
                1
            }
            Some(most) => {
                // The last copies, the innermost option first.
                for k in (least..most).rev() {
                    let at = start + k as usize * size;
                    if k + 1 < most {
                        self.seq(2, at);
                    }
                    self.opt(at);
                }
                u64::from(most > least)
            }
        };
        self.seq((least + options) as usize, start);
        Ok(())
    }

    /// The parts of the node at `i`, each by where it ends, the last first.
    fn parts(&self, i: usize) -> impl Iterator<Item = usize> {
        let n = match self.nodes[i] {
            X::Empty | X::Class(_) => 0,
            X::Seq(n) | X::Alt(n) => n as usize,
            X::Opt | X::Star | X::Tag => 1,
        };
        let mut end = i;
        (0..n).map(move |_| {
            let part = end - 1;
            end = self.first[part] as usize;
            part
        })
    }

    /// The pattern's automaton and width, `classes` the classes its nodes
    /// name; or a text with two readings, if the pattern is ambiguous. The
    /// tags that edges cross are there only if `tagged`: a named pattern is
    /// checked where it is defined, and never matched alone if it has any.
    pub fn automaton(&self, classes: &[Class], tagged: bool, budget: &Budget) -> Result<(Automaton, u32), Refused> {
        let mut tree = Tree::new(self, classes, tagged, budget)?;
        let edges = Edges::new(&mut tree, tagged)?;
        // The classes it reads, each once.
        let (mut own, mut reads, mut numbers) = (vec![], vec![], HashMap::new());
        for &class in &tree.positions {
            reads.push(*numbers.entry(class).or_insert_with(|| {
                own.push(classes[class as usize].clone());
                own.len() as u32 - 1
            }));
        }
        let seen = search(&edges, &own, &reads, budget)?;
        let width = degeneracy(&seen, budget)? + 1;
        let slots = if tagged { self.tags as usize } else { 0 };
        budget.step(tree.tags.len())?;
        let Edges { follows, follow, finals } = edges;
        // What a match looks up: at most a step for each of the targets and each group of characters.
        let runs: usize = own.iter().map(|c| c.runs().len()).sum();
        budget.step(follows.len() * (2 * runs + 2))?;
        let auto = Automaton::new(own, reads, follows, follow, &tree.tags, finals, slots);
        Ok((auto.expect("the states and slots are those of the pattern"), width))
    }
}

// ── bottom up ────────────────────────────────────────────────

/// The empty sequence of tags.
const NONE: u32 = Sequences::NONE;

/// The sequence `a`, then `b`.
fn join(tags: &mut Sequences, a: u32, b: u32) -> u32 {
    if a == NONE || b == NONE {
        return if a == NONE { b } else { a };
    }
    let first: Vec<Tag> = tags.tags(a).collect();
    first.into_iter().rev().fold(b, |rest, tag| tags.before(tag, rest))
}

/// The sequence `a` before each entry's; entries next to each other with one sequence share it.
fn prefix(tags: &mut Sequences, a: u32, entries: &[(u32, u32)]) -> Vec<(u32, u32)> {
    let mut last = None;
    entries
        .iter()
        .map(|&(p, own)| match last {
            Some((from, to)) if from == own => (p, to),
            _ => {
                let to = join(tags, a, own);
                last = Some((own, to));
                (p, to)
            }
        })
        .collect()
}

/// The empty reading of a node: whether it crosses tags, and which, if they are wanted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Null {
    tagged: bool,
    tags: u32,
}

const PLAIN: Null = Null { tagged: false, tags: NONE };

#[derive(Debug, Clone)]
enum Kind {
    /// No position: only its empty reading.
    Null,
    Pos(u32),
    Seq(Vec<u32>),
    Alt(Vec<u32>),
    Star(u32),
    /// An option, or a tag, which has its slot.
    Around(u32, Option<u32>),
}

/// A node with positions, or with tags, which comes after its parts.
struct Node {
    kind: Kind,
    /// Its one empty reading, if it reads the empty text.
    null: Option<Null>,
    /// The row of the positions it may begin with.
    first: u32,
    /// Those reached by crossing tags from its start, each with them, if they are wanted: in order.
    crossing: Vec<(u32, u32)>,
}

/// An expansion without its parts that have neither a position nor a tag.
struct Tree<'a> {
    nodes: Vec<Node>,
    root: u32,
    /// The class of each position: position `p` is state `p + 1`.
    positions: Vec<u32>,
    firsts: Rows,
    tags: Sequences,
    budget: &'a Budget,
}

impl Tree<'_> {
    /// The tree of `e`; or, where a node has two different empty readings,
    /// what an error says. At most one is kept for each node, the first: no
    /// two parts of a pattern have a tag in common, so two readings are the
    /// same only if neither crosses any (§9.6).
    fn new<'a>(e: &Expansion, classes: &[Class], tagged: bool, budget: &'a Budget) -> Result<Tree<'a>, Refused> {
        let class = |x: &X| if let X::Class(c) = x { Some(*c) } else { None };
        let positions: Vec<u32> = e.nodes.iter().filter_map(class).collect();
        let firsts = Rows::new(1, positions.len() + 1);
        let mut t = Tree { nodes: vec![], root: 0, positions, firsts, tags: Sequences::default(), budget };
        // Per node of the expansion, its node here; a node of its own for the empty text.
        t.add(Kind::Null, Some(PLAIN), 0, vec![])?;
        let mut of: Vec<u32> = Vec::with_capacity(e.nodes.len());
        let (mut position, mut slot) = (0, 0);
        for (i, x) in e.nodes.iter().enumerate() {
            let mut parts: Vec<u32> = e.parts(i).map(|p| of[p]).collect();
            budget.step(1 + parts.len())?;
            parts.reverse();
            let node = match x {
                X::Empty => Some(0),
                X::Class(_) => {
                    position += 1;
                    let row = t.firsts.add();
                    t.firsts.set(row as usize, position);
                    Some(t.add(Kind::Pos(position), None, row, vec![])?)
                }
                X::Seq(_) => Some(t.seq(parts, tagged)?),
                X::Alt(_) => t.alt(parts)?,
                X::Opt => t.around(parts[0], None)?,
                X::Star => t.star(parts[0])?,
                X::Tag => {
                    slot += 1;
                    Some(t.tag(parts[0], slot - 1, tagged)?)
                }
            };
            let node = node.ok_or_else(|| Refused::Ambiguous(twice(e, i, classes)))?;
            of.push(node);
        }
        t.root = of.last().copied().unwrap_or(0);
        Ok(t)
    }

    fn add(&mut self, kind: Kind, null: Option<Null>, first: u32, crossing: Vec<(u32, u32)>) -> Result<u32, Over> {
        self.budget.step(crossing.len())?;
        self.nodes.push(Node { kind, null, first, crossing });
        Ok(self.nodes.len() as u32 - 1)
    }

    fn node(&self, i: u32) -> &Node {
        &self.nodes[i as usize]
    }

    fn is_null(&self, i: u32) -> bool {
        matches!(self.node(i).kind, Kind::Null)
    }

    fn seq(&mut self, mut parts: Vec<u32>, tagged: bool) -> Result<u32, Over> {
        // Parts that read only the empty text, without tags, say nothing.
        parts.retain(|&p| !(self.is_null(p) && self.node(p).null == Some(PLAIN)));
        match parts[..] {
            [] => return Ok(0),
            [one] => return Ok(one),
            _ => {}
        }
        let row = self.firsts.add();
        let mut crossing = vec![];
        let mut before = Some(PLAIN);
        for &p in &parts {
            let Some(so_far) = before else { break };
            let Node { null, first, .. } = *self.node(p);
            self.firsts.merge(row, first);
            if so_far.tags == NONE {
                crossing.extend_from_slice(&self.nodes[p as usize].crossing);
            } else {
                // Every position it begins with is reached across the tags before it.
                let begins = every(&self.firsts, first, &self.nodes[p as usize].crossing);
                crossing.extend(prefix(&mut self.tags, so_far.tags, &begins));
            }
            before = null.map(|n| Null {
                tagged: so_far.tagged || n.tagged,
                tags: if tagged { join(&mut self.tags, so_far.tags, n.tags) } else { NONE },
            });
        }
        let kind = if parts.iter().all(|&p| self.is_null(p)) { Kind::Null } else { Kind::Seq(parts) };
        self.add(kind, before, row, crossing)
    }

    /// None if two parts read the empty text differently.
    fn alt(&mut self, parts: Vec<u32>) -> Result<Option<u32>, Over> {
        let row = self.firsts.add();
        let (mut null, mut crossing): (Option<Null>, _) = (None, vec![]);
        for &p in &parts {
            let node = &self.nodes[p as usize];
            null = match (null, node.null) {
                (Some(a), Some(b)) if a.tagged || b.tagged => return Ok(None),
                (a, b) => a.or(b),
            };
            crossing.extend_from_slice(&node.crossing);
            self.firsts.merge(row, node.first);
        }
        let parts: Vec<u32> = parts.into_iter().filter(|&p| !self.is_null(p)).collect();
        Ok(Some(match parts[..] {
            // Two parts or more, none of which crosses tags.
            [] => 0,
            [one] if self.node(one).null == null => one,
            _ => self.add(Kind::Alt(parts), null, row, crossing)?,
        }))
    }

    /// An option (`slot` none). None if the part reads the empty text across tags.
    fn around(&mut self, part: u32, slot: Option<u32>) -> Result<Option<u32>, Over> {
        let Node { null, first, ref crossing, .. } = *self.node(part);
        Ok(match null {
            Some(n) if n.tagged => None,
            Some(_) => Some(part),
            None => {
                let crossing = crossing.clone();
                Some(self.add(Kind::Around(part, slot), Some(PLAIN), first, crossing)?)
            }
        })
    }

    fn star(&mut self, part: u32) -> Result<Option<u32>, Over> {
        let Node { ref kind, null, first, .. } = *self.node(part);
        Ok(match (kind, null) {
            (_, Some(n)) if n.tagged => None,
            (Kind::Null | Kind::Star(_), _) => Some(part),
            // No tag stands in a repetition (§5.4).
            _ => Some(self.add(Kind::Star(part), Some(PLAIN), first, vec![])?),
        })
    }

    fn tag(&mut self, part: u32, slot: u32, tagged: bool) -> Result<u32, Over> {
        let Node { null, first, .. } = *self.node(part);
        let (mut tags, mut crossing) = (NONE, vec![]);
        if tagged {
            let open = self.tags.before(Tag::Open(slot), NONE);
            let begins = every(&self.firsts, first, &self.nodes[part as usize].crossing);
            crossing = prefix(&mut self.tags, open, &begins);
            if let Some(n) = null {
                let close = self.tags.before(Tag::Close(slot), NONE);
                let inside = join(&mut self.tags, n.tags, close);
                tags = join(&mut self.tags, open, inside);
            }
        }
        let null = null.map(|_| Null { tagged: true, tags });
        let kind = if self.is_null(part) { Kind::Null } else { Kind::Around(part, Some(slot)) };
        self.add(kind, null, first, crossing)
    }
}

/// Every position of the row `row`, with the tags of `crossing` where it has any, in order.
fn every(rows: &Rows, row: u32, crossing: &[(u32, u32)]) -> Vec<(u32, u32)> {
    let mut crossing = crossing.iter().peekable();
    bits(rows.row(row as usize)).map(|p| (p, crossing.next_if(|(q, _)| *q == p).map_or(NONE, |(_, t)| *t))).collect()
}

/// What an error says of the node at `at`, which reads the empty text in
/// two ways: a text whose reading passes through it, every other part read
/// by a shortest text. Only its beginning is shown.
fn twice(e: &Expansion, at: usize, classes: &[Class]) -> String {
    // Per node, a shortest text, or how one begins.
    let mut shortest: Vec<Vec<char>> = Vec::with_capacity(e.nodes.len());
    const SHOWN: usize = 48;
    for (i, x) in e.nodes.iter().enumerate() {
        let mut parts: Vec<usize> = e.parts(i).collect();
        parts.reverse();
        shortest.push(match x {
            X::Empty | X::Opt | X::Star => vec![],
            X::Class(c) => classes[*c as usize].first().into_iter().collect(),
            X::Tag => shortest[parts[0]].clone(),
            X::Seq(_) => parts.iter().flat_map(|&p| shortest[p].iter().copied()).take(SHOWN).collect(),
            X::Alt(_) => parts.iter().map(|&p| &shortest[p]).min_by_key(|s| s.len()).cloned().unwrap_or_default(),
        });
    }
    // Outwards from the node: what stands before and after it in each sequence.
    let (mut before, mut after) = (vec![], vec![]);
    for i in at + 1..e.nodes.len() {
        if e.first[i] as usize <= at && matches!(e.nodes[i], X::Seq(_)) {
            let mut parts: Vec<usize> = e.parts(i).collect();
            parts.reverse();
            let here = parts.iter().position(|&p| p >= at).unwrap_or(0);
            let texts = |ps: &[usize]| ps.iter().flat_map(|&p| shortest[p].iter().copied()).collect::<Vec<char>>();
            before = [texts(&parts[..here]), before].concat();
            after.extend(texts(&parts[here + 1..]));
            before.truncate(SHOWN);
            after.truncate(SHOWN);
        }
    }
    before.into_iter().chain(after).collect()
}

// ── top down ─────────────────────────────────────────────────

/// What may follow the end of a node: positions, those reached by crossing
/// tags with them, and the tags crossed to the end of the text, if it may end there.
struct After {
    /// The row of the positions.
    row: u32,
    crossing: Vec<(u32, u32)>,
    end: Option<u32>,
}

/// The edges of the automaton, as [`Automaton::new`] takes them.
struct Edges {
    follows: Vec<Follow>,
    follow: Vec<u32>,
    finals: Vec<Option<u32>>,
}

impl Edges {
    fn new(t: &mut Tree, tagged: bool) -> Result<Edges, Over> {
        let budget = t.budget;
        let states = t.positions.len() + 1;
        let mut rows = Rows::new(1, states);
        let mut afters = vec![After { row: 0, crossing: vec![], end: Some(NONE) }];
        // Per node, what may follow it: one of `afters`; and per state.
        let mut of = vec![u32::MAX; t.nodes.len()];
        let mut follow = vec![0; states];
        of[t.root as usize] = 0;
        for i in (0..t.nodes.len()).rev().filter(|&i| i <= t.root as usize) {
            let mut after = of[i];
            if after == u32::MAX {
                continue;
            }
            budget.step(1)?;
            match std::mem::replace(&mut t.nodes[i].kind, Kind::Null) {
                Kind::Null => {}
                Kind::Pos(p) => follow[p as usize] = after,
                Kind::Alt(parts) => parts.iter().for_each(|&p| of[p as usize] = after),
                Kind::Around(part, None) => of[part as usize] = after,
                Kind::Around(part, Some(slot)) => {
                    if tagged {
                        let close = t.tags.before(Tag::Close(slot), NONE);
                        let After { row, ref crossing, end } = afters[after as usize];
                        let follows = every(&rows, row, crossing);
                        let crossing = prefix(&mut t.tags, close, &follows);
                        let end = end.map(|end| join(&mut t.tags, close, end));
                        budget.step(crossing.len())?;
                        afters.push(After { row, crossing, end });
                        after = afters.len() as u32 - 1;
                    }
                    of[part as usize] = after;
                }
                Kind::Star(part) => {
                    let After { row, ref crossing, end } = afters[after as usize];
                    budget.step(1 + crossing.len())?;
                    let (crossing, again) = (crossing.clone(), rows.copy(row));
                    rows.merge_from(again, &t.firsts, t.nodes[part as usize].first);
                    afters.push(After { row: again, crossing, end });
                    of[part as usize] = afters.len() as u32 - 1;
                }
                Kind::Seq(parts) => {
                    for part in parts.into_iter().rev() {
                        budget.step(1)?;
                        of[part as usize] = after;
                        let Node { null, first, ref crossing, .. } = t.nodes[part as usize];
                        let mut crossing = crossing.clone();
                        let (row, end) = match null {
                            None => (rows.add(), None),
                            Some(n) => {
                                let After { row, crossing: ref later, end } = afters[after as usize];
                                if t.firsts.is_empty(first) && n.tags == NONE {
                                    continue;
                                }
                                if n.tags == NONE {
                                    crossing.extend_from_slice(later);
                                } else {
                                    let follows = every(&rows, row, later);
                                    crossing.extend(prefix(&mut t.tags, n.tags, &follows));
                                }
                                crossing.sort_unstable();
                                (rows.copy(row), end.map(|end| join(&mut t.tags, n.tags, end)))
                            }
                        };
                        budget.step(crossing.len())?;
                        rows.merge_from(row, &t.firsts, first);
                        afters.push(After { row, crossing, end });
                        after = afters.len() as u32 - 1;
                    }
                }
            }
        }
        // The start goes on to what the whole may begin with.
        let Node { null, first, ref crossing, .. } = t.nodes[t.root as usize];
        let row = rows.add();
        rows.merge_from(row, &t.firsts, first);
        afters.push(After { row, crossing: crossing.clone(), end: null.map(|n| n.tags) });
        follow[0] = afters.len() as u32 - 1;
        Edges::of_states(&afters, &rows, follow, budget)
    }

    /// The edges of states that go on to `follow` of `afters`: each of these once.
    fn of_states(afters: &[After], rows: &Rows, mut follow: Vec<u32>, budget: &Budget) -> Result<Edges, Over> {
        let mut follows: Vec<Follow> = vec![];
        let mut numbers = vec![u32::MAX; afters.len()];
        let finals = follow.iter().map(|&a| afters[a as usize].end).collect();
        for f in &mut follow {
            let After { row, crossing, .. } = &afters[*f as usize];
            let number = &mut numbers[*f as usize];
            if *number == u32::MAX {
                *number = follows.len() as u32;
                let crossing = crossing.iter().copied().filter(|(_, t)| *t != NONE).collect();
                let targets: Vec<u32> = bits(rows.row(*row as usize)).collect();
                budget.step(1 + targets.len())?;
                follows.push(Follow { targets, crossing });
            }
            *f = *number;
        }
        Ok(Edges { follows, follow, finals })
    }

    fn targets(&self, state: u32) -> &[u32] {
        &self.follows[self.follow[state as usize] as usize].targets
    }
}

// ── rows ─────────────────────────────────────────────────────

/// Rows of bits over the states, 64 to a word.
struct Rows {
    words: usize,
    bits: Vec<u64>,
}

impl Rows {
    fn new(count: usize, states: usize) -> Rows {
        let words = states.div_ceil(64);
        Rows { words, bits: vec![0; count * words] }
    }

    /// One row more, empty: its number.
    fn add(&mut self) -> u32 {
        self.bits.resize(self.bits.len() + self.words, 0);
        (self.bits.len() / self.words) as u32 - 1
    }

    /// One row more, with the bits of `row`.
    fn copy(&mut self, row: u32) -> u32 {
        let start = row as usize * self.words;
        self.bits.extend_from_within(start..start + self.words);
        (self.bits.len() / self.words) as u32 - 1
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

    fn is_empty(&self, row: u32) -> bool {
        self.row(row as usize).iter().all(|&w| w == 0)
    }

    /// Adds the bits of the row `from`.
    fn merge(&mut self, row: u32, from: u32) {
        for w in 0..self.words {
            self.bits[row as usize * self.words + w] |= self.bits[from as usize * self.words + w];
        }
    }

    /// Adds the bits of the row `from` of `other`.
    fn merge_from(&mut self, row: u32, other: &Rows, from: u32) {
        self.row_mut(row as usize).iter_mut().zip(other.row(from as usize)).for_each(|(a, b)| *a |= b);
    }
}

/// How many bits are set in a row.
fn count(row: &[u64]) -> usize {
    row.iter().map(|w| w.count_ones() as usize).sum()
}

/// The bits set in a row, in order.
fn bits(row: &[u64]) -> impl Iterator<Item = u32> {
    row.iter().zip(0..).flat_map(|(&w, i)| {
        std::iter::successors(Some(w), |w| Some(w & w.wrapping_sub(1)))
            .take_while(|w| *w != 0)
            .map(move |w| i * 64 + w.trailing_zeros())
    })
}

// ── ambiguity and width ──────────────────────────────────────

/// Which positions some text reaches together (§7.5, co-live), as rows; or a
/// text with two different paths through the automaton (§5.5): the
/// characters of the pairs that lead to where the search stopped, then where
/// two paths meet, the state they step into and on to an end.
fn search(edges: &Edges, classes: &[Class], reads: &[u32], budget: &Budget) -> Result<Rows, Refused> {
    let states = reads.len() + 1;
    let mut targets = Rows::new(states, states);
    for state in 0..states as u32 {
        budget.step(1 + edges.targets(state).len())?;
        edges.targets(state).iter().for_each(|&t| targets.set(state as usize, t));
    }
    let finals: Vec<bool> = edges.finals.iter().map(Option::is_some).collect();
    // The class each state reads; the start has none.
    let of: Vec<u32> = [0].into_iter().chain(reads.iter().copied()).collect();
    let meets = meet_rows(classes, reads, budget)?;
    pair_search(&targets, &meets, &of, &finals, budget)?.map_err(|stop| {
        let class = |state: u32| &classes[of[state as usize] as usize];
        let steps = std::iter::successors(Some(stop.at), |&k| Some(stop.pairs[k].2).filter(|&f| f != usize::MAX));
        let mut cs: Vec<char> = steps
            .filter(|&k| stop.pairs[k].2 != usize::MAX)
            .filter_map(|k| class(stop.pairs[k].0).meet(class(stop.pairs[k].1)))
            .collect();
        cs.reverse();
        if let Some(t) = stop.meet {
            cs.extend(class(t).first());
            cs.extend(to_end(edges, t).into_iter().filter_map(|p| class(p).first()));
        }
        Refused::Ambiguous(cs.into_iter().collect())
    })
}

/// For each class, the row of the positions whose classes meet it (§9.6's
/// note, the second part): the characters are grouped by the positions that
/// read them, and a class meets those that read one of its groups.
fn meet_rows(classes: &[Class], reads: &[u32], budget: &Budget) -> Result<Rows, Over> {
    budget.step(classes.iter().map(|c| 2 * c.runs().len()).sum())?;
    let alphabet = Alphabet::new(classes, reads);
    let mut meets = Rows::new(classes.len(), reads.len() + 1);
    // Per class, the last group it was seen in.
    let mut seen = vec![0; classes.len()];
    for group in 1..alphabet.groups() {
        let row = alphabet.row(group);
        budget.step(1 + count(row))?;
        for state in bits(row) {
            let class = reads[state as usize - 1] as usize;
            if std::mem::replace(&mut seen[class], group) != group {
                meets.row_mut(class).iter_mut().zip(row).for_each(|(m, a)| *m |= a);
            }
        }
    }
    Ok(meets)
}

/// The states of a shortest way from the state `from` to one where a text may end.
fn to_end(edges: &Edges, from: u32) -> Vec<u32> {
    let mut back: Vec<Option<u32>> = vec![None; edges.follow.len()];
    let mut queue = VecDeque::from([from]);
    back[from as usize] = Some(from);
    while let Some(p) = queue.pop_front() {
        if edges.finals[p as usize].is_some() {
            let steps = std::iter::successors(Some(p), |&q| back[q as usize]).take_while(|&q| q != from);
            let mut way: Vec<u32> = steps.collect();
            way.reverse();
            return way;
        }
        for &t in edges.targets(p) {
            if back[t as usize].is_none() {
                back[t as usize] = Some(p);
                queue.push_back(t);
            }
        }
    }
    vec![] // not reached: every position lies on a text the pattern accepts
}

/// The degeneracy of the graph whose rows these are (§7.5): a vertex with the
/// fewest neighbours left is taken away, again and again, and the largest
/// number of neighbours any had then is given.
fn degeneracy(rows: &Rows, budget: &Budget) -> Result<u32, Over> {
    let vertices = rows.bits.len() / rows.words;
    let mut left = vec![u64::MAX; rows.words];
    let neighbours = |v: usize, left: &[u64]| -> Vec<u64> {
        let mut row: Vec<u64> = rows.row(v).iter().zip(left).map(|(a, b)| a & b).collect();
        row[v / 64] &= !(1 << (v % 64));
        row
    };
    let mut degree: Vec<u32> =
        (0..vertices).map(|v| neighbours(v, &left).iter().map(|w| w.count_ones()).sum()).collect();
    budget.step(degree.iter().map(|&d| 1 + d as usize).sum())?;
    // The vertices by their degree; one whose degree fell since is there again.
    let mut by_degree: Vec<Vec<u32>> = vec![vec![]; vertices + 1];
    degree.iter().zip(0..).for_each(|(&d, v)| by_degree[d as usize].push(v));
    let (mut most, mut d) = (0, 0);
    while d < by_degree.len() {
        let Some(v) = by_degree[d].pop() else {
            d += 1;
            continue;
        };
        let v = v as usize;
        if left[v / 64] >> (v % 64) & 1 == 0 || degree[v] as usize != d {
            continue;
        }
        most = most.max(d as u32);
        left[v / 64] &= !(1 << (v % 64));
        for w in bits(&neighbours(v, &left)) {
            degree[w as usize] -= 1;
            by_degree[degree[w as usize] as usize].push(w);
        }
        d = d.saturating_sub(1);
    }
    Ok(most)
}

/// Whether every text the automaton accepts is a tag, `[A-Z][A-Za-z0-9_]*`
/// (§4.3): it doesn't accept the empty text, a first position reads only
/// `A`–`Z`, and every position only `[A-Za-z0-9_]`. Every position lies on
/// an accepted text (its class is never empty), so this is exact.
pub fn accepts_only_tags(auto: &Automaton) -> bool {
    const UPPER: &[(u32, u32)] = &[(65, 90)];
    const WORD: &[(u32, u32)] = &[(48, 57), (65, 90), (95, 95), (97, 122)];
    let within = |class: &Class, allowed: &[(u32, u32)]| {
        class.runs().iter().all(|&(lo, hi)| allowed.iter().any(|&(a, b)| a <= lo && hi <= b))
    };
    let class = |state: u32| &auto.classes[auto.reads[state as usize - 1] as usize];
    let starts = &auto.follows[auto.follow[0] as usize].targets;
    auto.finals[0].is_none()
        && starts.iter().all(|&p| within(class(p), UPPER))
        && auto.classes.iter().all(|c| within(c, WORD))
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
/// x's, `finals` whether each state may end the text. The pairs found when no
/// text has two readings, as the rows of the positions paired with each; else
/// where it stopped: two different states reached by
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
///
/// Its steps are counted a few thousand pairs at a time: the pairs, and the x taken from them.
fn pair_search(
    targets: &Rows,
    meets: &Rows,
    of: &[u32],
    finals: &[bool],
    budget: &Budget,
) -> Result<Result<Rows, Stop>, Over> {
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
    let (mut i, mut steps) = (0, 0);
    while i < pairs.len() {
        if i % 4096 == 0 {
            budget.step(std::mem::take(&mut steps))?;
        }
        steps += 1;
        let (p, q, _) = pairs[i];
        let (tp, tq) = (targets.row(p as usize), targets.row(q as usize));
        let (sp, sq) = (&tspan[p as usize], &tspan[q as usize]);
        if p != q
            && let Some(w) = (sp.start.max(sq.start)..sp.end.min(sq.end)).find(|&w| tp[w] & tq[w] != 0)
        {
            let meet = (w * 64) as u32 + (tp[w] & tq[w]).trailing_zeros();
            return Ok(Err(Stop { pairs, at: i, meet: Some(meet) })); // two paths meet
        }
        for w in sp.clone() {
            let k = q as usize * words + w;
            let mut xs = tp[w] & !taken[k];
            taken[k] |= xs;
            steps += xs.count_ones() as usize;
            while xs != 0 {
                let x = (w * 64) as u32 + xs.trailing_zeros();
                xs &= xs - 1;
                let c = of[x as usize] as usize;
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
                            return Ok(Err(Stop { pairs, at, meet: None })); // both may end
                        }
                    }
                }
            }
        }
        i += 1;
    }
    budget.step(steps)?;
    Ok(Ok(Rows { words, bits: seen }))
}
