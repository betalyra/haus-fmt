package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.hausfmt.RuleAst.Pat;

/**
 * The position automaton of a pattern (spec/rules.md §5.5): Glushkov's, with the tags of captures
 * and of the uses of named patterns with conditions crossed on its edges. Its states are the start
 * and the positions of the pattern's expansion. It is built from a pattern whose limits were
 * checked (at most 1024 positions, 128 levels), decides ambiguity exactly, and matches a text in
 * one pass with at most one path per state.
 */
final class RuleAutomaton {
  private RuleAutomaton() {}

  /** The character sets and named patterns a pattern refers to. */
  interface Names {
    /** The code points of a character set as ranges {@code [lo, hi, lo, hi, …]}, or null for a named pattern. */
    int[] set(String name);

    /** The body of a named pattern. */
    Pat body(String name);

    /** Whether a named pattern has conditions: its uses are tags. */
    boolean marker(String name);
  }

  /** A tag of the expansion, in post-order: a capture, or the use of a named pattern with conditions. */
  record TagSite(RuleAst.Cap cap, String pattern, int owner) {
    boolean marker() {
      return cap == null;
    }
  }

  /** The owner of a tag that is the pattern's own: the {@code is} or tag clause sees it. */
  static final int TOP = -1;
  /** The owner of a tag inside a named pattern without conditions: no one sees it (§5.3). */
  static final int NOBODY = -2;

  /** A pattern that is ambiguous (§5.5). */
  static final class Ambiguous extends RuntimeException {
    private static final long serialVersionUID = 1L;

    Ambiguous() {
      super("ambiguous", null, false, false);
    }
  }

  private static final int[] NO_TAGS = new int[0];

  private record Entry(int pos, int[] tags) {}

  /** A piece of the automaton: the first and last positions of a part, with the tags crossed. */
  private static final class Frag {
    final List<Entry> first;
    final List<Entry> last;
    final int[] nullTags; // the tags of the empty reading, or null if there is none

    Frag(List<Entry> first, List<Entry> last, int[] nullTags) {
      this.first = first;
      this.last = last;
      this.nullTags = nullTags;
    }
  }

  /** Builds the automaton of a pattern; its tags in post-order. */
  static Built build(Pat p, Names names) {
    Builder b = new Builder(names);
    Frag f = b.build(p);
    return b.finish(f);
  }

  /** The automaton and its tags. */
  record Built(Matcher matcher, List<TagSite> tags, boolean ambiguous) {}

  private static final class Builder {
    final Names names;
    final List<int[]> sets = new ArrayList<>();
    final Map<Long, int[]> edges = new HashMap<>();
    final List<TagSite> tags = new ArrayList<>();
    /** The scopes of the named patterns being expanded: the marker's id, or NOBODY; TOP outside any. */
    final List<int[]> scopes = new ArrayList<>();
    boolean ambiguous;
    int placeholders;

    Builder(Names names) {
      this.names = names;
    }

    int owner() {
      return scopes.isEmpty() ? TOP : scopes.get(scopes.size() - 1)[0];
    }

    int position(int[] set) {
      sets.add(set);
      return sets.size() - 1;
    }

    void edge(int from, int to, int[] t) {
      long key = (long) from << 32 | to;
      int[] old = edges.putIfAbsent(key, t);
      if (old != null && !Arrays.equals(old, t)) {
        ambiguous = true;
      }
    }

    Frag build(Pat p) {
      if (p instanceof RuleAst.Lit l) {
        if (l.cps().length == 0) {
          return new Frag(List.of(), List.of(), NO_TAGS);
        }
        int prev = -1;
        int first = -1;
        for (int cp : l.cps()) {
          int q = position(new int[] {cp, cp});
          if (prev >= 0) {
            edge(prev, q, NO_TAGS);
          } else {
            first = q;
          }
          prev = q;
        }
        return new Frag(List.of(new Entry(first, NO_TAGS)), List.of(new Entry(prev, NO_TAGS)), null);
      }
      if (p instanceof RuleAst.Range r) {
        int q = position(new int[] {r.from().codePointAt(0), r.to().codePointAt(0)});
        return single(q);
      }
      if (p instanceof RuleAst.Ref r) {
        int[] set = names.set(r.name());
        if (set != null) {
          return single(position(set));
        }
        boolean marker = names.marker(r.name());
        // A marker's id comes after its body's tags (post-order): they own a placeholder until then.
        int placeholder = marker ? -100 - placeholders++ : NOBODY;
        scopes.add(new int[] {placeholder});
        Frag f = build(names.body(r.name()));
        scopes.remove(scopes.size() - 1);
        if (!marker) {
          return f;
        }
        int id = tags.size();
        for (int i = 0; i < id; i++) {
          TagSite t = tags.get(i);
          if (t.owner() == placeholder) {
            tags.set(i, new TagSite(t.cap(), t.pattern(), id));
          }
        }
        tags.add(new TagSite(null, r.name(), owner()));
        return tag(f, id);
      }
      if (p instanceof RuleAst.Seq s) {
        Frag acc = build(s.parts().get(0));
        for (int i = 1; i < s.parts().size(); i++) {
          acc = seq(acc, build(s.parts().get(i)));
        }
        return acc;
      }
      if (p instanceof RuleAst.Alt a) {
        Frag acc = build(a.alts().get(0));
        for (int i = 1; i < a.alts().size(); i++) {
          acc = alt(acc, build(a.alts().get(i)));
        }
        return acc;
      }
      if (p instanceof RuleAst.Opt o) {
        return opt(build(o.p()));
      }
      if (p instanceof RuleAst.Star s) {
        return star(build(s.p()));
      }
      if (p instanceof RuleAst.Count c) {
        int n = c.n().intValueExact();
        Frag acc = new Frag(List.of(), List.of(), NO_TAGS);
        for (int i = 0; i < n; i++) {
          acc = seq(acc, build(c.p()));
        }
        if (c.m() == null) {
          return seq(acc, star(build(c.p())));
        }
        int k = c.m().intValueExact() - n;
        if (k == 0) {
          return acc;
        }
        // p*n..m: n copies, then m - n copies nested in options: (p (p (p)?)?)?.
        List<Frag> copies = new ArrayList<>(k);
        for (int i = 0; i < k; i++) {
          copies.add(build(c.p()));
        }
        Frag x = opt(copies.get(k - 1));
        for (int i = k - 2; i >= 0; i--) {
          x = opt(seq(copies.get(i), x));
        }
        return seq(acc, x);
      }
      if (p instanceof RuleAst.Group g) {
        return build(g.p());
      }
      RuleAst.Cap cap = (RuleAst.Cap) p;
      int owner = owner();
      Frag f = build(cap.p());
      int id = tags.size();
      tags.add(new TagSite(cap, null, owner));
      return tag(f, id);
    }

    Frag single(int q) {
      return new Frag(List.of(new Entry(q, NO_TAGS)), List.of(new Entry(q, NO_TAGS)), null);
    }

    Frag seq(Frag a, Frag b) {
      for (Entry x : a.last) {
        for (Entry y : b.first) {
          edge(x.pos, y.pos, concat(x.tags, y.tags));
        }
      }
      List<Entry> first = new ArrayList<>(a.first);
      if (a.nullTags != null) {
        for (Entry y : b.first) {
          first.add(new Entry(y.pos, concat(a.nullTags, y.tags)));
        }
      }
      List<Entry> last = new ArrayList<>(b.last);
      if (b.nullTags != null) {
        for (Entry x : a.last) {
          last.add(new Entry(x.pos, concat(x.tags, b.nullTags)));
        }
      }
      int[] nul = a.nullTags != null && b.nullTags != null ? concat(a.nullTags, b.nullTags) : null;
      return new Frag(first, last, nul);
    }

    Frag alt(Frag a, Frag b) {
      List<Entry> first = new ArrayList<>(a.first);
      first.addAll(b.first);
      List<Entry> last = new ArrayList<>(a.last);
      last.addAll(b.last);
      int[] nul = a.nullTags != null ? a.nullTags : b.nullTags;
      if (a.nullTags != null && b.nullTags != null && !Arrays.equals(a.nullTags, b.nullTags)) {
        ambiguous = true;
      }
      return new Frag(first, last, nul);
    }

    Frag opt(Frag a) {
      if (a.nullTags != null && a.nullTags.length > 0) {
        ambiguous = true;
      }
      return new Frag(a.first, a.last, NO_TAGS);
    }

    Frag star(Frag a) {
      for (Entry x : a.last) {
        for (Entry y : a.first) {
          edge(x.pos, y.pos, concat(x.tags, y.tags));
        }
      }
      if (a.nullTags != null && a.nullTags.length > 0) {
        ambiguous = true;
      }
      return new Frag(a.first, a.last, NO_TAGS);
    }

    Frag tag(Frag a, int id) {
      int[] open = {2 * id};
      int[] close = {2 * id + 1};
      List<Entry> first = new ArrayList<>(a.first.size());
      for (Entry x : a.first) {
        first.add(new Entry(x.pos, concat(open, x.tags)));
      }
      List<Entry> last = new ArrayList<>(a.last.size());
      for (Entry x : a.last) {
        last.add(new Entry(x.pos, concat(x.tags, close)));
      }
      int[] nul = a.nullTags == null ? null : concat(concat(open, a.nullTags), close);
      return new Frag(first, last, nul);
    }

    Built finish(Frag f) {
      int n = sets.size();
      int start = n;
      List<List<int[]>> out = new ArrayList<>(n + 1);
      for (int i = 0; i <= n; i++) {
        out.add(new ArrayList<>());
      }
      for (Map.Entry<Long, int[]> e : edges.entrySet()) {
        int from = (int) (e.getKey() >>> 32);
        int to = (int) (long) e.getKey();
        out.get(from).add(edgeOf(to, e.getValue()));
      }
      for (Entry x : f.first) {
        out.get(start).add(edgeOf(x.pos, x.tags));
      }
      int[][] finals = new int[n + 1][];
      for (Entry x : f.last) {
        if (finals[x.pos] != null && !Arrays.equals(finals[x.pos], x.tags)) {
          ambiguous = true;
        }
        finals[x.pos] = x.tags;
      }
      if (f.nullTags != null) {
        finals[start] = f.nullTags;
      }
      Matcher m = new Matcher(sets, out, finals, tags.size());
      if (!ambiguous) {
        ambiguous = m.ambiguous();
      }
      return new Built(m, List.copyOf(tags), ambiguous);
    }

    /** An edge: the target, then the tags crossed. */
    private static int[] edgeOf(int to, int[] tags) {
      int[] e = new int[1 + tags.length];
      e[0] = to;
      System.arraycopy(tags, 0, e, 1, tags.length);
      return e;
    }

    private static int[] concat(int[] a, int[] b) {
      if (a.length == 0) {
        return b;
      }
      if (b.length == 0) {
        return a;
      }
      int[] c = Arrays.copyOf(a, a.length + b.length);
      System.arraycopy(b, 0, c, a.length, b.length);
      return c;
    }
  }

  /**
   * Matches texts with the automaton: one pass over the code points, at most one path per state
   * (the pattern is unambiguous), the tags' offsets shared between paths and copied only on an
   * edge that crosses a tag (§9.6).
   */
  static final class Matcher {
    final int n;
    final int start;
    /** Per position: its code points as ranges, and its ASCII members as two masks. */
    final int[][] ranges;
    final long[] lowMask;
    final long[] highMask;
    final boolean[] beyondAscii;
    /** Per state: the targets of its edges, and the tags each crosses (null for none). */
    final int[][] targets;
    final int[][][] edgeTags;
    /** Per state: the tags crossed at the end when the state accepts, or null. */
    final int[][] finals;
    final int tagCount;
    /**
     * For automata of at most {@link #TABLE_STATES} states: per state and ASCII character, the
     * edge that reads it, -1 for none, -2 for several; else null.
     */
    final int[] ascii;
    /** Whether no state has two edges that read a common character: the one path is walked, without copies. */
    final boolean deterministic;
    /**
     * A deterministic automaton's table, when it has one: per state and ASCII character, the next
     * state, -1 for none; and the tags the edge crosses (null for none).
     */
    final int[] nextState;
    final int[][] nextTags;

    static final int TABLE_STATES = 256;
    private static final int[] NONE = new int[0];

    /** The work arrays of the simulation, one set per thread: a match allocates nothing per state. */
    private static final class Scratch {
      int[] cur;
      int[] nxt;
      int[][] curTags;
      int[][] nxtTags;
      final int[] stamp;
      int step;

      Scratch(int states) {
        cur = new int[states];
        nxt = new int[states];
        curTags = new int[states][];
        nxtTags = new int[states][];
        stamp = new int[states];
      }
    }

    private final ThreadLocal<Scratch> scratch;

    Matcher(List<int[]> sets, List<List<int[]>> out, int[][] finals, int tagCount) {
      n = sets.size();
      start = n;
      ranges = sets.toArray(new int[0][]);
      lowMask = new long[n];
      highMask = new long[n];
      beyondAscii = new boolean[n];
      for (int q = 0; q < n; q++) {
        int[] r = ranges[q];
        for (int i = 0; i < r.length; i += 2) {
          for (int c = r[i]; c <= Math.min(r[i + 1], 127); c++) {
            if (c < 64) {
              lowMask[q] |= 1L << c;
            } else {
              highMask[q] |= 1L << (c - 64);
            }
          }
          if (r[i + 1] > 127) {
            beyondAscii[q] = true;
          }
        }
      }
      targets = new int[n + 1][];
      edgeTags = new int[n + 1][][];
      for (int p = 0; p <= n; p++) {
        List<int[]> es = out.get(p);
        es.sort((a, b) -> Integer.compare(a[0], b[0]));
        targets[p] = new int[es.size()];
        edgeTags[p] = new int[es.size()][];
        for (int i = 0; i < es.size(); i++) {
          int[] e = es.get(i);
          targets[p][i] = e[0];
          edgeTags[p][i] = e.length == 1 ? null : Arrays.copyOfRange(e, 1, e.length);
        }
      }
      this.finals = finals;
      this.tagCount = tagCount;
      int states = n + 1;
      scratch = ThreadLocal.withInitial(() -> new Scratch(states));
      boolean det = true;
      for (int p = 0; p <= n && det; p++) {
        int[] t = targets[p];
        for (int i = 0; i < t.length && det; i++) {
          for (int j = i + 1; j < t.length; j++) {
            if (overlap(t[i], t[j])) {
              det = false;
              break;
            }
          }
        }
      }
      deterministic = det;
      if (n + 1 <= TABLE_STATES) {
        ascii = new int[(n + 1) * 128];
        Arrays.fill(ascii, -1);
        for (int p = 0; p <= n; p++) {
          int[] t = targets[p];
          for (int e = 0; e < t.length; e++) {
            for (int c = 0; c < 128; c++) {
              if (contains(t[e], c)) {
                int at = p * 128 + c;
                ascii[at] = ascii[at] == -1 ? e : -2;
              }
            }
          }
        }
      } else {
        ascii = null;
      }
      if (deterministic && ascii != null) {
        nextState = new int[ascii.length];
        nextTags = new int[ascii.length][];
        for (int i = 0; i < ascii.length; i++) {
          int e = ascii[i];
          int p = i >> 7;
          nextState[i] = e < 0 ? -1 : targets[p][e];
          nextTags[i] = e < 0 ? null : edgeTags[p][e];
        }
      } else {
        nextState = null;
        nextTags = null;
      }
    }

    boolean contains(int q, int cp) {
      if (cp < 64) {
        return (lowMask[q] >>> cp & 1) != 0;
      }
      if (cp < 128) {
        return (highMask[q] >>> (cp - 64) & 1) != 0;
      }
      if (!beyondAscii[q]) {
        return false;
      }
      int[] r = ranges[q];
      for (int i = 0; i < r.length; i += 2) {
        if (cp >= r[i] && cp <= r[i + 1]) {
          return true;
        }
      }
      return false;
    }

    /** Whether two positions read a common character. */
    boolean overlap(int a, int b) {
      if ((lowMask[a] & lowMask[b]) != 0 || (highMask[a] & highMask[b]) != 0) {
        return true;
      }
      if (!beyondAscii[a] || !beyondAscii[b]) {
        return false;
      }
      int[] x = ranges[a];
      int[] y = ranges[b];
      for (int i = 0; i < x.length; i += 2) {
        for (int j = 0; j < y.length; j += 2) {
          if (Math.max(x[i], Math.max(y[j], 128)) <= Math.min(x[i + 1], y[j + 1])) {
            return true;
          }
        }
      }
      return false;
    }

    /** Whether the start accepts the empty text and the pattern reads only tags (§4.3). */
    boolean onlyTags() {
      if (finals[start] != null) {
        return false;
      }
      boolean[] later = new boolean[n];
      for (int p = 0; p < n; p++) {
        for (int q : targets[p]) {
          later[q] = true;
        }
      }
      for (int q : targets[start]) {
        if (!within(q, FIRST)) {
          return false;
        }
      }
      for (int q = 0; q < n; q++) {
        if (later[q] && !within(q, LATER)) {
          return false;
        }
      }
      return true;
    }

    private static final int[] FIRST = {'A', 'Z'};
    private static final int[] LATER = {'0', '9', 'A', 'Z', '_', '_', 'a', 'z'};

    /** Whether every code point of position {@code q} is in one of the ranges {@code allowed}, which don't touch. */
    private boolean within(int q, int[] allowed) {
      int[] r = ranges[q];
      for (int i = 0; i < r.length; i += 2) {
        boolean in = false;
        for (int j = 0; j < allowed.length; j += 2) {
          if (r[i] >= allowed[j] && r[i + 1] <= allowed[j + 1]) {
            in = true;
          }
        }
        if (!in) {
          return false;
        }
      }
      return true;
    }

    /**
     * Whether two different paths read one text (§5.5). Every state is on a path that accepts,
     * so paths that part from one state on one character, to two different states, read a text
     * twice exactly when they can go on to accept the same rest: they meet again in one state, or
     * both accept at once. That is searched over the pairs of states that two such paths reach.
     */
    boolean ambiguous() {
      int states = n + 1;
      boolean[] seen = new boolean[states * states];
      ArrayDeque<int[]> work = new ArrayDeque<>();
      for (int p = 0; p <= n; p++) {
        int[] t = targets[p];
        for (int i = 0; i < t.length; i++) {
          for (int j = i + 1; j < t.length; j++) {
            if (overlap(t[i], t[j]) && visit(seen, states, t[i], t[j], work)) {
              return true;
            }
          }
        }
      }
      while (!work.isEmpty()) {
        int[] pq = work.poll();
        int[] a = targets[pq[0]];
        int[] b = targets[pq[1]];
        for (int x : a) {
          for (int y : b) {
            if (overlap(x, y) && visit(seen, states, x, y, work)) {
              return true;
            }
          }
        }
      }
      return false;
    }

    /** Marks the pair of two paths' states; true when it shows ambiguity. */
    private boolean visit(boolean[] seen, int states, int x, int y, ArrayDeque<int[]> work) {
      if (x == y) {
        return true;
      }
      int a = Math.min(x, y);
      int b = Math.max(x, y);
      if (finals[a] != null && finals[b] != null) {
        return true;
      }
      if (!seen[a * states + b]) {
        seen[a * states + b] = true;
        work.add(new int[] {a, b});
      }
      return false;
    }

    /**
     * The offsets of the tags of the one reading of {@code s}, open and close of each, -1 for
     * a tag that takes no part; or null if the pattern doesn't accept {@code s}.
     */
    int[] match(String s) {
      return deterministic ? walk(s) : simulate(s);
    }

    /** The edge of state {@code p} that reads {@code cp}, in a deterministic automaton; -1 for none. */
    private int edge(int p, int cp) {
      if (cp < 128 && ascii != null) {
        return ascii[p * 128 + cp];
      }
      int[] t = targets[p];
      for (int e = 0; e < t.length; e++) {
        if (contains(t[e], cp)) {
          return e;
        }
      }
      return -1;
    }

    /** The one path of a deterministic automaton, its tags' offsets written in place. */
    private int[] walk(String s) {
      int[] tags = tagCount == 0 ? NONE : new int[2 * tagCount];
      Arrays.fill(tags, -1);
      int p = start;
      int len = s.length();
      int[] table = nextState;
      for (int i = 0; i < len; ) {
        char ch = s.charAt(i);
        if (ch < 128 && table != null) {
          int at = p << 7 | ch;
          int q = table[at];
          if (q < 0) {
            return null;
          }
          int[] et = nextTags[at];
          if (et != null) {
            for (int a : et) {
              tags[a] = i;
            }
          }
          p = q;
          i++;
          continue;
        }
        int cp = Character.isSurrogate(ch) ? s.codePointAt(i) : ch;
        int e = edge(p, cp);
        if (e < 0) {
          return null;
        }
        int[] et = edgeTags[p][e];
        if (et != null) {
          for (int a : et) {
            tags[a] = i;
          }
        }
        p = targets[p][e];
        i += cp > 0xffff ? 2 : 1;
      }
      int[] f = finals[p];
      if (f == null) {
        return null;
      }
      for (int a : f) {
        tags[a] = len;
      }
      return tags;
    }

    /** Every path at once, at most one per state; tags copied only on an edge that crosses one. */
    private int[] simulate(String s) {
      Scratch w = scratch.get();
      int[] cur = w.cur;
      int[][] curTags = w.curTags;
      int[] nxt = w.nxt;
      int[][] nxtTags = w.nxtTags;
      int[] stamp = w.stamp;
      int curCount = 1;
      cur[0] = start;
      int[] none = tagCount == 0 ? NONE : new int[2 * tagCount];
      Arrays.fill(none, -1);
      curTags[0] = none;
      int len = s.length();
      for (int i = 0; i < len; ) {
        int cp = s.codePointAt(i);
        if (++w.step == Integer.MAX_VALUE) {
          Arrays.fill(stamp, 0);
          w.step = 1;
        }
        int step = w.step;
        int nxtCount = 0;
        for (int k = 0; k < curCount; k++) {
          int p = cur[k];
          int[] t = targets[p];
          int[][] et = edgeTags[p];
          int from = 0;
          int to = t.length;
          if (cp < 128 && ascii != null) {
            int e = ascii[p * 128 + cp];
            if (e == -1) {
              continue;
            }
            if (e >= 0) {
              from = e;
              to = e + 1;
            }
          }
          for (int e = from; e < to; e++) {
            int q = t[e];
            if (stamp[q] == step || !contains(q, cp)) {
              continue;
            }
            stamp[q] = step;
            int[] tags = curTags[k];
            if (et[e] != null) {
              tags = apply(tags, et[e], i);
            }
            nxt[nxtCount] = q;
            nxtTags[nxtCount] = tags;
            nxtCount++;
          }
        }
        if (nxtCount == 0) {
          w.cur = cur;
          w.nxt = nxt;
          w.curTags = curTags;
          w.nxtTags = nxtTags;
          return null;
        }
        int[] swap = cur;
        cur = nxt;
        nxt = swap;
        int[][] swapTags = curTags;
        curTags = nxtTags;
        nxtTags = swapTags;
        curCount = nxtCount;
        i += Character.charCount(cp);
      }
      // The arrays swapped places: keep them for the next match.
      w.cur = cur;
      w.nxt = nxt;
      w.curTags = curTags;
      w.nxtTags = nxtTags;
      for (int k = 0; k < curCount; k++) {
        int[] f = finals[cur[k]];
        if (f != null) {
          return f.length == 0 ? curTags[k].clone() : apply(curTags[k], f, len);
        }
      }
      return null;
    }

    private static int[] apply(int[] tags, int[] actions, int at) {
      int[] t = tags.clone();
      for (int a : actions) {
        t[a] = at;
      }
      return t;
    }
  }
}
