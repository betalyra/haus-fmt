package org.hausfmt;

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
 * checked (at most 1024 positions, 128 levels) as §9.6's note says, in row operations bounded by
 * the use's load cost (§7.8); it decides ambiguity exactly, by the masked pair search, and matches
 * a text in one pass with at most one path per state.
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

  private static final int[] NO_TAGS = new int[0];
  /** Two different tag sequences to one position (§9.6): two readings, where a position's edges come to it. */
  private static final int[] CLASH = {-1};

  /** Builds the automaton of a pattern; its tags in post-order. */
  static Built build(Pat p, Names names) {
    Builder b = new Builder(names);
    int root = b.build(p);
    return b.finish(root);
  }

  /** The automaton and its tags. */
  record Built(Matcher matcher, List<TagSite> tags, boolean ambiguous) {}

  /** The kinds of the nodes of an expansion. */
  private static final byte POS = 0;
  private static final byte EMPTY = 1;
  private static final byte SEQ = 2;
  private static final byte ALT = 3;
  private static final byte OPT = 4;
  private static final byte STAR = 5;
  private static final byte TAG = 6;

  private static int[] concat(int[] a, int[] b) {
    if (a == CLASH || b == CLASH) {
      return CLASH;
    }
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

  /**
   * The expansion of a pattern (named patterns inlined, counts copied) in post-order, each node after its children
   * and the root last, and its automaton built from it.
   */
  private static final class Builder {
    final Names names;
    final List<int[]> sets = new ArrayList<>();
    final List<TagSite> tags = new ArrayList<>();
    /** The scopes of the named patterns being expanded: the marker's id, or NOBODY; TOP outside any. */
    final List<int[]> scopes = new ArrayList<>();
    int placeholders;
    byte[] kind = new byte[64];
    /** A position's number, or a tag's. */
    int[] arg = new int[64];
    int[][] kids = new int[64][];
    int count;

    Builder(Names names) {
      this.names = names;
    }

    int owner() {
      return scopes.isEmpty() ? TOP : scopes.get(scopes.size() - 1)[0];
    }

    int node(byte k, int a, int[] ch) {
      if (count == kind.length) {
        kind = Arrays.copyOf(kind, 2 * count);
        arg = Arrays.copyOf(arg, 2 * count);
        kids = Arrays.copyOf(kids, 2 * count);
      }
      kind[count] = k;
      arg[count] = a;
      kids[count] = ch;
      return count++;
    }

    int position(int[] set) {
      sets.add(set);
      return node(POS, sets.size() - 1, null);
    }

    int seq(List<Integer> items) {
      if (items.isEmpty()) {
        return node(EMPTY, -1, null);
      }
      if (items.size() == 1) {
        return items.get(0);
      }
      return node(SEQ, -1, items.stream().mapToInt(Integer::intValue).toArray());
    }

    int build(Pat p) {
      if (p instanceof RuleAst.Lit l) {
        List<Integer> chars = new ArrayList<>(l.cps().length);
        for (int cp : l.cps()) {
          chars.add(position(new int[] {cp, cp}));
        }
        return seq(chars);
      }
      if (p instanceof RuleAst.Range r) {
        return position(new int[] {r.from().codePointAt(0), r.to().codePointAt(0)});
      }
      if (p instanceof RuleAst.Ref r) {
        int[] set = names.set(r.name());
        if (set != null) {
          return position(set);
        }
        boolean marker = names.marker(r.name());
        // A marker's id comes after its body's tags (post-order): they own a placeholder until then.
        int placeholder = marker ? -100 - placeholders++ : NOBODY;
        scopes.add(new int[] {placeholder});
        int body = build(names.body(r.name()));
        scopes.remove(scopes.size() - 1);
        if (!marker) {
          return body;
        }
        int id = tags.size();
        for (int i = 0; i < id; i++) {
          TagSite t = tags.get(i);
          if (t.owner() == placeholder) {
            tags.set(i, new TagSite(t.cap(), t.pattern(), id));
          }
        }
        tags.add(new TagSite(null, r.name(), owner()));
        return node(TAG, id, new int[] {body});
      }
      if (p instanceof RuleAst.Seq s) {
        List<Integer> parts = new ArrayList<>(s.parts().size());
        for (Pat q : s.parts()) {
          parts.add(build(q));
        }
        return seq(parts);
      }
      if (p instanceof RuleAst.Alt a) {
        if (a.alts().size() == 1) {
          return build(a.alts().get(0));
        }
        int[] parts = new int[a.alts().size()];
        for (int i = 0; i < parts.length; i++) {
          parts[i] = build(a.alts().get(i));
        }
        return node(ALT, -1, parts);
      }
      if (p instanceof RuleAst.Opt o) {
        return node(OPT, -1, new int[] {build(o.p())});
      }
      if (p instanceof RuleAst.Star s) {
        return node(STAR, -1, new int[] {build(s.p())});
      }
      if (p instanceof RuleAst.Count c) {
        int n = c.n().intValueExact();
        int m = c.m() == null ? -1 : c.m().intValueExact();
        int markNodes = count;
        int markSets = sets.size();
        int markTags = tags.size();
        int one = build(c.p());
        if (m == 0 || sets.size() == markSets && tags.size() == markTags) {
          // A part without positions or tags reads the empty text one way and nothing else, as "" does: its copies
          // are one "" (§9.6: what loading builds stays within the use's cost).
          count = markNodes;
          sets.subList(markSets, sets.size()).clear();
          tags.subList(markTags, tags.size()).clear();
          return node(EMPTY, -1, null);
        }
        // p*n..m: n copies, then m - n copies nested in options: (p (p (p)?)?)?; p*n..: n copies and a star.
        int total = m < 0 ? n + 1 : m;
        List<Integer> copies = new ArrayList<>(total);
        copies.add(one);
        for (int i = 1; i < total; i++) {
          copies.add(build(c.p()));
        }
        List<Integer> parts = new ArrayList<>(copies.subList(0, n));
        if (m < 0) {
          parts.add(node(STAR, -1, new int[] {copies.get(n)}));
        } else if (m > n) {
          int x = node(OPT, -1, new int[] {copies.get(m - 1)});
          for (int i = m - 2; i >= n; i--) {
            x = node(OPT, -1, new int[] {node(SEQ, -1, new int[] {copies.get(i), x})});
          }
          parts.add(x);
        }
        return seq(parts);
      }
      if (p instanceof RuleAst.Group g) {
        return build(g.p());
      }
      RuleAst.Cap cap = (RuleAst.Cap) p;
      int owner = owner();
      int body = build(cap.p());
      int id = tags.size();
      tags.add(new TagSite(cap, null, owner));
      return node(TAG, id, new int[] {body});
    }

    /**
     * The automaton of the expansion whose root is {@code root} (§9.6, the note's part 1), in a few row operations per
     * node: bottom up, each node's one empty reading (a second one is two readings) and the row of its first
     * positions; then top down, the row {@code after(n)} of the positions that may follow the end of each node, whose
     * value at a position is its edges. Then the masked pair search ({@link Matcher#ambiguous}).
     */
    Built finish(int root) {
      int n = sets.size();
      int start = n;
      int w = (n + 64) >>> 6;
      boolean tagged = !tags.isEmpty();
      boolean ambiguous = false;
      // Bottom up: the empty reading (null: none) and the first positions with the tags crossed before them.
      int[][] nul = new int[count][];
      long[] first = new long[count * w];
      List<Map<Integer, int[]>> firstTags = new ArrayList<>(tagged ? count : 0);
      for (int i = 0; i < count; i++) {
        Map<Integer, int[]> ft = Map.of();
        int[] ch = kids[i];
        switch (kind[i]) {
          case POS -> first[i * w + (arg[i] >>> 6)] |= 1L << arg[i];
          case EMPTY -> nul[i] = NO_TAGS;
          case SEQ -> {
            int[] e = NO_TAGS;
            Map<Integer, int[]> tagsSoFar = tagged ? new HashMap<>() : ft;
            for (int c : ch) {
              if (e == null) {
                break;
              }
              or(first, i * w, first, c * w, w);
              if (tagged) {
                // The parts' positions are their own: the rows don't overlap.
                tagsSoFar.putAll(prefixed(e, first, c * w, w, firstTags.get(c)));
              }
              e = nul[c] == null ? null : concat(e, nul[c]);
            }
            nul[i] = e;
            ft = tagsSoFar;
          }
          case ALT -> {
            int[] e = null;
            Map<Integer, int[]> tagsSoFar = tagged ? new HashMap<>() : ft;
            for (int c : ch) {
              if (nul[c] != null) {
                if (e != null && !Arrays.equals(e, nul[c])) {
                  ambiguous = true; // two readings of the empty text of a part
                }
                e = nul[c];
              }
              or(first, i * w, first, c * w, w);
              if (tagged) {
                tagsSoFar.putAll(firstTags.get(c));
              }
            }
            nul[i] = e;
            ft = tagsSoFar;
          }
          case OPT, STAR -> {
            int c = ch[0];
            if (nul[c] != null && nul[c].length > 0) {
              ambiguous = true; // an empty reading that crosses tags, and the one that skips the part
            }
            nul[i] = NO_TAGS;
            System.arraycopy(first, c * w, first, i * w, w);
            ft = tagged ? firstTags.get(c) : ft;
          }
          default -> { // TAG
            int c = ch[0];
            int[] open = {2 * arg[i]};
            nul[i] = nul[c] == null ? null : concat(concat(open, nul[c]), new int[] {2 * arg[i] + 1});
            System.arraycopy(first, c * w, first, i * w, w);
            ft = tagged ? prefixed(open, first, c * w, w, firstTags.get(c)) : ft;
          }
        }
        if (tagged) {
          firstTags.add(ft);
        }
        if (ambiguous) {
          return new Built(null, List.copyOf(tags), true);
        }
      }
      // Top down: the positions that may follow the end of each node, with the tags crossed on the way, and the tags
      // to the end of the text if it may end there (null if not).
      long[] after = new long[count * w];
      List<Map<Integer, int[]>> afterTags = new ArrayList<>(tagged ? count : 0);
      for (int i = 0; tagged && i < count; i++) {
        afterTags.add(Map.of());
      }
      int[][] afterEnd = new int[count][];
      afterEnd[root] = NO_TAGS;
      int[][] targets = new int[n + 1][];
      int[][][] edgeTags = new int[n + 1][][];
      int[][] finals = new int[n + 1][];
      long[] cur = new long[w];
      for (int i = count - 1; i >= 0; i--) {
        int[] ch = kids[i];
        switch (kind[i]) {
          case POS -> {
            int p = arg[i];
            Map<Integer, int[]> at = tagged ? afterTags.get(i) : Map.of();
            int size = 0;
            for (int k = 0; k < w; k++) {
              size += Long.bitCount(after[i * w + k]);
            }
            int[] to = new int[size];
            int[][] et = new int[size][];
            int e = 0;
            for (int k = 0; k < w; k++) {
              for (long bits = after[i * w + k]; bits != 0; bits &= bits - 1) {
                int q = k << 6 | Long.numberOfTrailingZeros(bits);
                int[] t = at.get(q);
                if (t == CLASH) {
                  return new Built(null, List.copyOf(tags), true); // two ways from p to q, crossing different tags
                }
                to[e] = q;
                et[e++] = t == null || t.length == 0 ? null : t;
              }
            }
            targets[p] = to;
            edgeTags[p] = et;
            finals[p] = afterEnd[i];
          }
          case SEQ -> {
            System.arraycopy(after, i * w, cur, 0, w);
            Map<Integer, int[]> t = tagged ? afterTags.get(i) : Map.of();
            int[] end = afterEnd[i];
            for (int j = ch.length - 1; j >= 0; j--) {
              int c = ch[j];
              System.arraycopy(cur, 0, after, c * w, w);
              if (tagged) {
                afterTags.set(c, t);
              }
              afterEnd[c] = end;
              if (j == 0) {
                break;
              }
              if (nul[c] != null) { // through c's empty reading
                if (tagged) {
                  t = merged(first, c * w, firstTags.get(c), cur, 0, prefixed(nul[c], cur, 0, w, t), w);
                }
                end = end == null ? null : concat(nul[c], end);
                or(cur, 0, first, c * w, w);
              } else {
                System.arraycopy(first, c * w, cur, 0, w);
                t = tagged ? firstTags.get(c) : t;
                end = null;
              }
            }
          }
          case ALT, OPT -> {
            for (int c : ch) {
              System.arraycopy(after, i * w, after, c * w, w);
              if (tagged) {
                afterTags.set(c, afterTags.get(i));
              }
              afterEnd[c] = afterEnd[i];
            }
          }
          case STAR -> {
            int c = ch[0];
            if (tagged) {
              afterTags.set(c, merged(first, c * w, firstTags.get(c), after, i * w, afterTags.get(i), w));
            }
            System.arraycopy(after, i * w, after, c * w, w);
            or(after, c * w, first, c * w, w);
            afterEnd[c] = afterEnd[i];
          }
          case TAG -> {
            int c = ch[0];
            int[] close = {2 * arg[i] + 1};
            System.arraycopy(after, i * w, after, c * w, w);
            if (tagged) {
              afterTags.set(c, prefixed(close, after, i * w, w, afterTags.get(i)));
            }
            afterEnd[c] = afterEnd[i] == null ? null : concat(close, afterEnd[i]);
          }
          default -> {} // EMPTY
        }
      }
      Map<Integer, int[]> st = tagged ? firstTags.get(root) : Map.of();
      int size = 0;
      for (int k = 0; k < w; k++) {
        size += Long.bitCount(first[root * w + k]);
      }
      targets[start] = new int[size];
      edgeTags[start] = new int[size][];
      int e = 0;
      for (int k = 0; k < w; k++) {
        for (long bits = first[root * w + k]; bits != 0; bits &= bits - 1) {
          int q = k << 6 | Long.numberOfTrailingZeros(bits);
          int[] t = st.get(q);
          targets[start][e] = q;
          edgeTags[start][e++] = t == null || t.length == 0 ? null : t;
        }
      }
      finals[start] = nul[root];
      Matcher m = new Matcher(sets, targets, edgeTags, finals, tags.size());
      return new Built(m, List.copyOf(tags), m.ambiguous());
    }

    /** Ors the {@code w} words of {@code from} at {@code f} into {@code into} at {@code i}. */
    private static void or(long[] into, int i, long[] from, int f, int w) {
      for (int k = 0; k < w; k++) {
        into[i + k] |= from[f + k];
      }
    }

    /** The tags of the positions of a row ({@code w} words of {@code row} at {@code at}) with {@code before} first. */
    private static Map<Integer, int[]> prefixed(int[] before, long[] row, int at, int w, Map<Integer, int[]> tags) {
      if (before.length == 0) {
        return tags;
      }
      Map<Integer, int[]> out = new HashMap<>();
      for (int k = 0; k < w; k++) {
        for (long bits = row[at + k]; bits != 0; bits &= bits - 1) {
          int q = k << 6 | Long.numberOfTrailingZeros(bits);
          out.put(q, concat(before, tags.getOrDefault(q, NO_TAGS)));
        }
      }
      return out;
    }

    /** The tags of the union of two rows; a position in both with two different tag sequences is {@link #CLASH}. */
    private static Map<Integer, int[]> merged(long[] a, int atA, Map<Integer, int[]> tagsA, long[] b, int atB,
        Map<Integer, int[]> tagsB, int w) {
      if (tagsA.isEmpty() && tagsB.isEmpty()) {
        return Map.of();
      }
      Map<Integer, int[]> out = new HashMap<>(tagsB);
      out.putAll(tagsA);
      for (int k = 0; k < w; k++) {
        for (long bits = a[atA + k] & b[atB + k]; bits != 0; bits &= bits - 1) {
          int q = k << 6 | Long.numberOfTrailingZeros(bits);
          int[] x = tagsA.getOrDefault(q, NO_TAGS);
          int[] y = tagsB.getOrDefault(q, NO_TAGS);
          if (x == CLASH || y == CLASH || !Arrays.equals(x, y)) {
            out.put(q, CLASH);
          }
        }
      }
      return out;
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

    Matcher(List<int[]> sets, int[][] targets, int[][][] edgeTags, int[][] finals, int tagCount) {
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
      this.targets = targets;
      this.edgeTags = edgeTags;
      this.finals = finals;
      this.tagCount = tagCount;
      int states = n + 1;
      scratch = ThreadLocal.withInitial(() -> new Scratch(states));
      deterministic = isDeterministic();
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
      // A binary search over the sorted, disjoint ranges (§9.6: logarithmic in the set's ranges).
      int[] r = ranges[q];
      int lo = 0;
      int hi = r.length / 2 - 1;
      while (lo <= hi) {
        int mid = (lo + hi) >>> 1;
        if (cp < r[2 * mid]) {
          hi = mid - 1;
        } else if (cp > r[2 * mid + 1]) {
          lo = mid + 1;
        } else {
          return true;
        }
      }
      return false;
    }

    /**
     * Whether no state has two edges whose targets read a common character: each state's targets' ranges sorted and
     * compared with their neighbours, in time about the sum of their runs (which the load cost bounds, §7.8).
     */
    private boolean isDeterministic() {
      for (int p = 0; p <= n; p++) {
        int[] t = targets[p];
        if (t.length < 2) {
          continue;
        }
        int count = 0;
        for (int q : t) {
          count += ranges[q].length / 2;
        }
        long[] rs = new long[count];
        int k = 0;
        for (int q : t) {
          int[] r = ranges[q];
          for (int i = 0; i < r.length; i += 2) {
            rs[k++] = (long) r[i] << 32 | r[i + 1];
          }
        }
        Arrays.sort(rs);
        long hi = -1;
        for (long x : rs) {
          if ((x >>> 32) <= hi) {
            return false;
          }
          hi = x & 0xffffffffL;
        }
      }
      return true;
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
     * Whether two different paths read one text (§5.5): the masked pair search of spec/rules.md §9.6 (the note's
     * part 3), on rows of bits, in at most 2(P + 1)² row operations. Every state is on a path that accepts (no
     * character set is empty), so some text has two readings exactly when two different states that one text reaches
     * lead into one state, or are both final.
     *
     * <p>From the pair (start, start), for each pair (p, q) found, in any order: if p ≠ q and T(p) ∧ T(q) isn't
     * empty, two paths meet; else for each x in T(p) ∧ ¬taken[q], the row (x, q) is taken once: each y in T(q) ∧
     * meets(x) ∧ ¬seen[x] is a new pair (x, y), two readings if x ≠ y and both are final. The pairs found from (p, q)
     * through x don't depend on p; the test T(p) ∧ T(q) catches a meeting through an x taken earlier for q.
     */
    boolean ambiguous() {
      int states = n + 1;
      int w = (states + 63) >>> 6;
      long[] rows = new long[states * w];
      for (int p = 0; p <= n; p++) {
        for (int q : targets[p]) {
          rows[p * w + (q >>> 6)] |= 1L << q;
        }
      }
      long[] meets = meetRows(w);
      // taken[q]: the positions x whose row (x, q) is taken; seen[x]: the positions y paired with x (both orders).
      long[] taken = new long[states * w];
      long[] seen = new long[n * w];
      int[] work = new int[64];
      int top = 0;
      work[top++] = start;
      work[top++] = start;
      while (top > 0) {
        int q = work[--top];
        int p = work[--top];
        if (p != q) {
          for (int k = 0; k < w; k++) {
            if ((rows[p * w + k] & rows[q * w + k]) != 0) {
              return true;
            }
          }
        }
        for (int k = 0; k < w; k++) {
          long xs = rows[p * w + k] & ~taken[q * w + k];
          taken[q * w + k] |= xs;
          for (; xs != 0; xs &= xs - 1) {
            int x = k << 6 | Long.numberOfTrailingZeros(xs);
            for (int k2 = 0; k2 < w; k2++) {
              long ys = rows[q * w + k2] & meets[x * w + k2] & ~seen[x * w + k2];
              seen[x * w + k2] |= ys;
              for (; ys != 0; ys &= ys - 1) {
                int y = k2 << 6 | Long.numberOfTrailingZeros(ys);
                if (y != x) {
                  if (finals[x] != null && finals[y] != null) {
                    return true;
                  }
                  seen[y * w + (x >>> 6)] |= 1L << x;
                }
                if (top + 2 > work.length) {
                  work = Arrays.copyOf(work, 2 * work.length);
                }
                work[top++] = x;
                work[top++] = y;
              }
            }
          }
        }
      }
      return false;
    }

    /**
     * For each position, the row of the positions whose sets meet its own (§9.6, the note's part 2): the alphabet cut
     * into classes at the ends of the sets' ranges (at most 2R of them), each class with the row of the positions that
     * read it, and meets(x) the or of the rows of the classes in x's set; at most P × (2R + 1) row operations. The
     * class rows are the leaves of a segment tree, so a range of many classes takes about twice the logarithm of
     * their number (a set of wide ranges would otherwise or the rows of every class it spans).
     */
    private long[] meetRows(int w) {
      int bounds = 0;
      for (int[] r : ranges) {
        bounds += r.length;
      }
      int[] cuts = new int[bounds];
      int k = 0;
      for (int[] r : ranges) {
        for (int i = 0; i < r.length; i += 2) {
          cuts[k++] = r[i];
          cuts[k++] = r[i + 1] + 1;
        }
      }
      Arrays.sort(cuts);
      int classes = 0;
      for (int i = 0; i < cuts.length; i++) {
        if (i == 0 || cuts[i] != cuts[i - 1]) {
          cuts[classes++] = cuts[i];
        }
      }
      // tree[v * w ..]: node v's row. Leaf classes + c: the positions whose sets hold class c (the code points from
      // cuts[c] to cuts[c + 1] - 1); node v < classes: the or of nodes 2v and 2v + 1.
      long[] tree = new long[2 * classes * w];
      for (int x = 0; x < n; x++) {
        int[] r = ranges[x];
        for (int i = 0; i < r.length; i += 2) {
          for (int c = Arrays.binarySearch(cuts, 0, classes, r[i]); cuts[c] <= r[i + 1]; c++) {
            tree[(classes + c) * w + (x >>> 6)] |= 1L << x;
          }
        }
      }
      for (int v = classes - 1; v > 0; v--) {
        for (int j = 0; j < w; j++) {
          tree[v * w + j] = tree[2 * v * w + j] | tree[(2 * v + 1) * w + j];
        }
      }
      long[] meets = new long[n * w];
      for (int x = 0; x < n; x++) {
        int[] r = ranges[x];
        for (int i = 0; i < r.length; i += 2) {
          // The classes from lo's to the one before hi + 1's, as tree leaves [a, b): the or of the nodes covering them.
          int a = classes + Arrays.binarySearch(cuts, 0, classes, r[i]);
          int b = classes + Arrays.binarySearch(cuts, 0, classes, r[i + 1] + 1);
          for (; a < b; a >>>= 1, b >>>= 1) {
            if ((a & 1) != 0) {
              orRow(meets, x * w, tree, a++ * w, w);
            }
            if ((b & 1) != 0) {
              orRow(meets, x * w, tree, --b * w, w);
            }
          }
        }
      }
      return meets;
    }

    private static void orRow(long[] into, int at, long[] from, int start, int w) {
      for (int j = 0; j < w; j++) {
        into[at + j] |= from[start + j];
      }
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
