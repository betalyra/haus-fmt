package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.hausfmt.RuleAutomaton.Alphabet;
import org.hausfmt.RuleAutomaton.Follow;

/**
 * A pattern, expanded (spec/rules.md §5.5): named patterns inlined, counts copied. {@link
 * #automaton} builds its position automaton, says whether it is ambiguous, and gives its width
 * (§7.5), in {@code O(N + P² + P × R)} row operations (§9.6), in three parts. Bottom up, each node
 * gets its one empty reading and the positions it may begin with, and nodes without positions are
 * left out. Top down, each gets the positions that may follow its end: the edges. Then the pair
 * search looks for a text with two readings, and leaves behind which positions some text reaches
 * together, whose graph gives the width.
 *
 * <p>The nodes inside a node stand before it, in one run of the list, so that the whole ends at the
 * last and a copy of a part is a copy of its run. Every part of this is a loop over a list: a
 * pattern can stand for one nested as deep as the load cost allows. Its positions and its tags are
 * numbered in the order in which they stand there: a tag's number is its slot.
 */
final class RuleExpansion {
  private static final byte EMPTY = 0;
  private static final byte SET = 1; // one character of the set arg
  private static final byte SEQ = 2; // arg parts, one after the other
  private static final byte ALT = 3; // one of arg parts
  private static final byte OPT = 4;
  private static final byte STAR = 5;
  private static final byte TAG = 6; // a capture, or a use of a named pattern with conditions

  private byte[] kind = new byte[8];
  private int[] arg = new int[8];
  /** Per node, where its run starts. */
  private int[] first = new int[8];
  private int size;
  private int slots;
  private final LoadMeter meter;

  RuleExpansion(LoadMeter meter) {
    this.meter = meter;
  }

  /** Where the next part will start. */
  int end() {
    return size;
  }

  int slots() {
    return slots;
  }

  private void room(int more) {
    if (size + more > kind.length) {
      int n = Math.max(2 * kind.length, size + more);
      kind = Arrays.copyOf(kind, n);
      arg = Arrays.copyOf(arg, n);
      first = Arrays.copyOf(first, n);
    }
  }

  private void add(byte k, int a, int start) {
    room(1);
    kind[size] = k;
    arg[size] = a;
    first[size++] = start;
  }

  /** One character of the set with this number. */
  void set(int number) {
    add(SET, number, size);
  }

  /** The last {@code n} parts, from {@code start} on, one after the other. */
  void seq(int n, int start) {
    if (n == 0) {
      add(EMPTY, 0, size);
    } else if (n > 1) {
      add(SEQ, n, start);
    }
  }

  /** One of the last {@code n} parts, from {@code start} on. */
  void alt(int n, int start) {
    add(ALT, n, start);
  }

  /** The part from {@code start} on, or the empty text. */
  void opt(int start) {
    add(OPT, 1, start);
  }

  void star(int start) {
    add(STAR, 1, start);
  }

  /** A tag around the part from {@code start} on: its slot. */
  int tag(int start) {
    add(TAG, 1, start);
    return slots++;
  }

  /** Another pattern's expansion as the next part, its slots numbered from {@link #slots} on. */
  void append(RuleExpansion o) {
    copy(o, 0, o.size);
    slots += o.slots;
  }

  /** Adds a copy of the nodes of {@code o} from {@code from} to {@code to}, whole parts. */
  private void copy(RuleExpansion o, int from, int to) {
    int n = to - from;
    meter.step(n);
    room(n);
    System.arraycopy(o.kind, from, kind, size, n);
    System.arraycopy(o.arg, from, arg, size, n);
    for (int i = 0; i < n; i++) {
      first[size + i] = o.first[from + i] - from + size;
    }
    size += n;
  }

  /**
   * The part from {@code start} on, which has no tags, {@code least} times and then up to {@code
   * most} times, or any number of times if that is negative (§5.5): {@code p … p (p (p)?)?} or
   * {@code p … p p*}.
   */
  void repeat(int start, int least, int most) {
    int part = size - start;
    int set = start; // the first node that reads something
    while (set < size && kind[set] != SET) {
      set++;
    }
    meter.step(set - start);
    if (most == 0 || set == size) {
      // Nothing but the empty text, however often.
      size = start;
      seq(0, start);
      return;
    }
    int copies = most < 0 ? least + 1 : most;
    meter.step(2L * copies); // the options and sequences around them
    for (int i = 1; i < copies; i++) {
      copy(this, start, start + part);
    }
    if (most < 0) {
      star(start + least * part);
    }
    // The last copies, the innermost option first.
    for (int k = most - 1; k >= least; k--) {
      if (k + 1 < most) {
        seq(2, start + k * part);
      }
      opt(start + k * part);
    }
    seq(least + (most < 0 || most > least ? 1 : 0), start);
  }

  // ── The automaton ──

  /** What a pattern compiles to: its automaton, null if it was only checked, and its width (§7.5). */
  record Built(RuleAutomaton automaton, int width) {}

  /** Some text has two different readings: how one begins, or null if that isn't known. */
  static final class Ambiguous extends Exception {
    private static final long serialVersionUID = 1L;

    Ambiguous(String text) {
      super(text, null, false, false);
    }
  }

  /**
   * The automaton and width of the pattern, {@code sets} being the character sets by number.
   * Without {@code match} it is only checked, and the tags that edges cross aren't worked out: a
   * named pattern, of any number of captures, is never matched alone.
   */
  Built automaton(List<int[]> sets, boolean match) throws Ambiguous {
    Tree tree = new Tree(match);
    Edges edges = new Edges(tree);
    meter.step(size);
    // The sets it reads, each once.
    Map<Integer, Integer> numbers = new HashMap<>();
    List<int[]> own = new ArrayList<>();
    int[] reads = new int[tree.positions];
    for (int i = 0, p = 0; i < size; i++) {
      if (kind[i] == SET) {
        Integer n = numbers.putIfAbsent(arg[i], own.size());
        if (n == null) {
          own.add(sets.get(arg[i]));
        }
        reads[p++] = n == null ? own.size() - 1 : n;
      }
    }
    meter.step(own.stream().mapToInt(set -> set.length).sum()); // the ends of their runs
    Alphabet alphabet = new Alphabet(own, reads);
    Rows together = edges.search(alphabet, own, reads);
    int width = degeneracy(together) + 1;
    if (match) {
      meter.step(tree.sequences.size);
      meter.step(RuleAutomaton.cells(edges.follow.length, alphabet.count())); // the table of steps
    }
    return new Built(match ? new RuleAutomaton(alphabet, edges.follow, tree.sequences.tags(), edges.finals, slots) : null, width);
  }

  /** Whether the pattern accepts only tags, {@code [A-Z][A-Za-z0-9_]*} (§4.3): every position is on some accepted text. */
  boolean onlyTags(List<int[]> sets) {
    Tree tree;
    try {
      tree = new Tree(false);
    } catch (Ambiguous e) {
      return false;
    }
    Node root = tree.nodes.get(tree.root);
    if (root.empty) {
      return false;
    }
    for (int i = 0, state = 0; i < size; i++) {
      if (kind[i] == SET && !within(sets.get(arg[i]), tree.firsts.has(root.first, ++state) ? FIRST : LATER)) {
        return false;
      }
    }
    return true;
  }

  private static final int[] FIRST = {'A', 'Z'};
  private static final int[] LATER = {'0', '9', 'A', 'Z', '_', '_', 'a', 'z'};

  /** Whether the runs of {@code set} are in those of {@code allowed}, which don't touch. */
  private static boolean within(int[] set, int[] allowed) {
    for (int i = 0; i < set.length; i += 2) {
      boolean in = false;
      for (int j = 0; j < allowed.length; j += 2) {
        in |= set[i] >= allowed[j] && set[i + 1] <= allowed[j + 1];
      }
      if (!in) {
        return false;
      }
    }
    return true;
  }

  // ── Rows of bits over the states ──

  private static final class Rows {
    final int words;
    long[] bits;
    int count;

    Rows(int count, int states) {
      this.count = count;
      this.words = (states + 63) / 64;
      this.bits = new long[count * words];
    }

    /** One row more, empty: its number. */
    int add() {
      if ((count + 1) * words > bits.length) {
        bits = Arrays.copyOf(bits, 2 * (count + 1) * words);
      }
      return count++;
    }

    void set(int row, int i) {
      bits[row * words + i / 64] |= 1L << i;
    }

    boolean has(int row, int i) {
      return (bits[row * words + i / 64] >>> i & 1) != 0;
    }

    void merge(int row, Rows o, int from) {
      for (int w = 0; w < words; w++) {
        bits[row * words + w] |= o.bits[from * words + w];
      }
    }

    int[] list(int row) {
      int n = 0;
      for (int w = 0; w < words; w++) {
        n += Long.bitCount(bits[row * words + w]);
      }
      int[] out = new int[n];
      n = 0;
      for (int w = 0; w < words; w++) {
        for (long b = bits[row * words + w]; b != 0; b &= b - 1) {
          out[n++] = w << 6 | Long.numberOfTrailingZeros(b);
        }
      }
      return out;
    }
  }

  // ── Tags crossed ──

  /** No tags. */
  private static final int NONE = RuleAutomaton.Tags.NONE;

  /**
   * Sequences of tags, each a tag and the sequence after it: they share their ends, and two that are
   * equal have one number. A tag is the opening (2·slot) or the closing (2·slot + 1) of a slot.
   */
  private static final class Sequences {
    private int[] tag = new int[8];
    private int[] rest = new int[8];
    // Those that go on with a sequence, and first those of one tag, are a list: its first by the number
    // of that sequence plus 1, and the one after each; 0 for none, else a number plus 1. They are few,
    // as a clause has at most 96 slots (rules.md §7.4).
    private int[] onto = new int[9];
    private int[] beside = new int[8];
    int size;

    /** The sequence of a tag, then those of {@code after}. */
    int before(int first, int after) {
      for (int i = onto[after + 1]; i != 0; i = beside[i - 1]) {
        if (tag[i - 1] == first) {
          return i - 1;
        }
      }
      if (size == tag.length) {
        tag = Arrays.copyOf(tag, 2 * size);
        rest = Arrays.copyOf(rest, 2 * size);
        beside = Arrays.copyOf(beside, 2 * size);
        onto = Arrays.copyOf(onto, 2 * size + 1);
      }
      tag[size] = first;
      rest[size] = after;
      beside[size] = onto[after + 1];
      onto[after + 1] = size + 1;
      return size++;
    }

    /** Them all, as an automaton has them. */
    RuleAutomaton.Tags tags() {
      return new RuleAutomaton.Tags(Arrays.copyOf(tag, size), Arrays.copyOf(rest, size));
    }

    private int[] list(int at) {
      int n = 0;
      for (int i = at; i != NONE; i = rest[i]) {
        n++;
      }
      int[] out = new int[n];
      n = 0;
      for (int i = at; i != NONE; i = rest[i]) {
        out[n++] = tag[i];
      }
      return out;
    }

    /** The sequence {@code a}, then {@code b}. */
    int join(int a, int b) {
      if (a == NONE || b == NONE) {
        return a == NONE ? b : a;
      }
      int[] tags = list(a);
      for (int i = tags.length - 1; i >= 0; i--) {
        b = before(tags[i], b);
      }
      return b;
    }

    /**
     * Every state of a row, reached across the sequence {@code a} and then what {@code crossing} has
     * for it; those next to each other with one sequence share the joined one.
     */
    Crossing prefix(int a, Rows rows, int row, Crossing crossing) {
      int[] states = rows.list(row);
      int[] tags = new int[states.length];
      int c = 0;
      int last = NONE;
      int joined = a;
      for (int i = 0; i < states.length; i++) {
        int own = NONE;
        if (c < crossing.states.length && crossing.states[c] == states[i]) {
          own = crossing.tags[c++];
        }
        if (own != last) {
          joined = join(a, own);
          last = own;
        }
        tags[i] = joined;
      }
      return new Crossing(states, tags);
    }
  }

  /** The states of a row that are reached by crossing tags, in order, each with its sequence. */
  private record Crossing(int[] states, int[] tags) {
    static final Crossing NOTHING = new Crossing(new int[0], new int[0]);

    /** Those of two rows without a state in common. */
    Crossing and(Crossing o) {
      if (states.length == 0 || o.states.length == 0) {
        return states.length == 0 ? o : this;
      }
      int n = states.length + o.states.length;
      int[] s = new int[n];
      int[] t = new int[n];
      for (int i = 0, a = 0, b = 0; i < n; i++) {
        boolean mine = b == o.states.length || a < states.length && states[a] < o.states[b];
        s[i] = mine ? states[a] : o.states[b];
        t[i] = mine ? tags[a++] : o.tags[b++];
      }
      return new Crossing(s, t);
    }
  }

  // ── Bottom up ──

  private static final int[] NO_PARTS = new int[0];

  /** A node with positions or tags, which comes after its parts. */
  private static final class Node {
    /** EMPTY for one without positions, SET, SEQ, ALT, STAR, OPT, or TAG. */
    final byte kind;
    final int[] parts;
    /** A SET: its state. A TAG: its slot. */
    final int arg;
    /** Whether it reads the empty text; if so, whether that crosses tags, and which, if they are wanted. */
    final boolean empty;
    final boolean emptyTagged;
    final int emptyTags;
    /** The row of the states it may begin with, and those of them reached by crossing tags from its start. */
    final int first;
    final Crossing crossing;

    Node(byte kind, int[] parts, int arg, boolean empty, boolean emptyTagged, int emptyTags, int first, Crossing crossing) {
      this.kind = kind;
      this.parts = parts;
      this.arg = arg;
      this.empty = empty;
      this.emptyTagged = emptyTagged;
      this.emptyTags = emptyTags;
      this.first = first;
      this.crossing = crossing;
    }
  }

  /**
   * The expansion without its parts that have neither a position nor a tag. A node with two different
   * empty readings is an ambiguity (§9.6), so one is kept for each, the first: no two parts have a tag
   * in common, so two readings are the same only if neither crosses any.
   */
  private final class Tree {
    /** Whether the tags crossed are wanted. */
    final boolean tagged;
    final List<Node> nodes = new ArrayList<>();
    final int root;
    final int positions;
    final Rows firsts;
    final Sequences sequences = new Sequences();

    Tree(boolean tagged) throws Ambiguous {
      this.tagged = tagged;
      meter.step(2L * size); // each node by itself, and as a part of another
      int count = 0;
      for (int i = 0; i < size; i++) {
        count += kind[i] == SET ? 1 : 0;
      }
      positions = count;
      firsts = new Rows(1, count + 1);
      // Per node of the expansion, its node here: node 0 is that of the empty text.
      add(new Node(EMPTY, NO_PARTS, 0, true, false, NONE, 0, Crossing.NOTHING));
      int[] of = new int[size];
      int state = 0;
      int slot = 0;
      for (int i = 0; i < size; i++) {
        of[i] = switch (kind[i]) {
          case SET -> {
            int row = firsts.add();
            firsts.set(row, ++state);
            yield add(new Node(SET, NO_PARTS, state, false, false, NONE, row, Crossing.NOTHING));
          }
          case SEQ -> seq(parts(i, of));
          case ALT -> alt(parts(i, of));
          case OPT, STAR -> around(kind[i], of[i - 1]);
          case TAG -> tag(of[i - 1], slot++);
          default -> 0;
        };
      }
      root = of[size - 1];
    }

    private int[] parts(int i, int[] of) {
      int[] out = new int[arg[i]];
      for (int k = out.length - 1, end = i; k >= 0; k--) {
        out[k] = of[end - 1];
        end = first[end - 1];
      }
      return out;
    }

    private int add(Node n) {
      if (n.crossing != Crossing.NOTHING) {
        meter.step(n.crossing.states.length);
      }
      nodes.add(n);
      return nodes.size() - 1;
    }

    private int seq(int[] all) {
      // Parts that read only the empty text, without tags, say nothing.
      int[] parts = Arrays.stream(all).filter(p -> p != 0).toArray();
      if (parts.length < 2) {
        return parts.length == 0 ? 0 : parts[0];
      }
      int row = firsts.add();
      Crossing crossing = Crossing.NOTHING;
      boolean empty = true;
      boolean emptyTagged = false;
      int tags = NONE;
      boolean reads = false;
      for (int p : parts) {
        Node n = nodes.get(p);
        reads |= n.kind != EMPTY;
        if (!empty) {
          continue;
        }
        firsts.merge(row, firsts, n.first);
        crossing = crossing.and(tags == NONE ? n.crossing : sequences.prefix(tags, firsts, n.first, n.crossing));
        empty = n.empty;
        emptyTagged |= n.emptyTagged;
        tags = empty && tagged ? sequences.join(tags, n.emptyTags) : NONE;
      }
      return add(new Node(reads ? SEQ : EMPTY, parts, 0, empty, empty && emptyTagged, tags, row, crossing));
    }

    private int alt(int[] all) throws Ambiguous {
      int row = firsts.add();
      Crossing crossing = Crossing.NOTHING;
      Node reading = null; // the one with the empty reading
      for (int p : all) {
        Node n = nodes.get(p);
        if (n.empty && reading != null && (reading.emptyTagged || n.emptyTagged)) {
          throw new Ambiguous(null);
        }
        reading = reading == null && n.empty ? n : reading;
        crossing = crossing.and(n.crossing);
        firsts.merge(row, firsts, n.first);
      }
      int[] parts = Arrays.stream(all).filter(p -> nodes.get(p).kind != EMPTY).toArray();
      boolean empty = reading != null;
      if (parts.length == 0) {
        return 0; // two parts or more, which read the empty text without tags
      }
      if (parts.length == 1 && nodes.get(parts[0]).empty == empty) {
        return parts[0];
      }
      return add(new Node(ALT, parts, 0, empty, empty && reading.emptyTagged,
          empty ? reading.emptyTags : NONE, row, crossing));
    }

    /** An option or a star. No tag stands in a repetition (§5.4), so a star's part crosses none. */
    private int around(byte k, int part) throws Ambiguous {
      Node n = nodes.get(part);
      if (n.emptyTagged) {
        throw new Ambiguous(null); // the empty reading that crosses tags, and the one that skips the part
      }
      if (n.kind == EMPTY || n.kind == STAR || k == OPT && n.empty) {
        return part;
      }
      return add(new Node(k, new int[] {part}, 0, true, false, NONE, n.first, n.crossing));
    }

    private int tag(int part, int slot) {
      Node n = nodes.get(part);
      Crossing crossing = Crossing.NOTHING;
      int tags = NONE;
      if (tagged) {
        int open = sequences.before(2 * slot, NONE);
        crossing = sequences.prefix(open, firsts, n.first, n.crossing);
        if (n.empty) {
          tags = sequences.join(open, sequences.join(n.emptyTags, sequences.before(2 * slot + 1, NONE)));
        }
      }
      return add(new Node(n.kind == EMPTY ? EMPTY : TAG, new int[] {part}, slot, n.empty, n.empty, tags, n.first, crossing));
    }
  }

  // ── Top down ──

  /**
   * What may follow the end of a node: states, those of them reached by crossing tags, and the tags
   * crossed to the end of the text, if it may end there.
   */
  private record After(int row, Crossing crossing, boolean ends, int tags) {}

  /** The edges of the automaton: per state, what follows it, and the tags to the end of the text. */
  private final class Edges {
    final Follow[] follow;
    /** Per state, the sequence of tags crossed to the end of the text; {@link RuleAutomaton#ENDLESS} if it can't end there. */
    final int[] finals;
    private final Sequences sequences;

    Edges(Tree t) {
      int states = t.positions + 1;
      Rows rows = new Rows(1, states);
      After[] of = new After[t.nodes.size()];
      After[] after = new After[states];
      of[t.root] = new After(0, Crossing.NOTHING, true, NONE);
      this.sequences = t.sequences;
      meter.step(2L * t.nodes.size());
      for (int i = t.root; i >= 0; i--) {
        After a = of[i];
        Node n = t.nodes.get(i);
        if (a == null) {
          continue;
        }
        switch (n.kind) {
          case SET -> after[n.arg] = a;
          case ALT -> {
            for (int p : n.parts) {
              of[p] = a;
            }
          }
          case OPT -> of[n.parts[0]] = a;
          case STAR -> {
            int again = rows.add();
            rows.merge(again, rows, a.row);
            rows.merge(again, t.firsts, t.nodes.get(n.parts[0]).first);
            of[n.parts[0]] = new After(again, a.crossing, a.ends, a.tags);
          }
          case TAG -> {
            if (t.tagged) {
              int close = sequences.before(2 * n.arg + 1, NONE);
              a = new After(a.row, sequences.prefix(close, rows, a.row, a.crossing), a.ends,
                  a.ends ? sequences.join(close, a.tags) : NONE);
              meter.step(a.crossing.states.length);
            }
            of[n.parts[0]] = a;
          }
          case SEQ -> {
            for (int k = n.parts.length - 1; k >= 0; k--) {
              Node part = t.nodes.get(n.parts[k]);
              of[n.parts[k]] = a;
              if (k > 0) {
                a = before(part, a, rows, t);
              }
            }
          }
          default -> { }
        }
      }
      // The start goes on to what the whole may begin with.
      Node root = t.nodes.get(t.root);
      int row = rows.add();
      rows.merge(row, t.firsts, root.first);
      after[0] = new After(row, root.crossing, root.empty, root.emptyTags);
      follow = new Follow[states];
      finals = new int[states];
      Map<After, Follow> done = new HashMap<>();
      for (int s = 0; s < states; s++) {
        After a = after[s];
        finals[s] = a.ends ? a.tags : RuleAutomaton.ENDLESS;
        meter.step(1);
        follow[s] = done.computeIfAbsent(a, x -> {
          meter.step(rows.words);
          return Follow.of(Arrays.copyOfRange(rows.bits, x.row * rows.words, (x.row + 1) * rows.words),
              x.crossing.states, x.crossing.tags);
        });
      }
    }

    /** What may follow what stands before {@code part}, whose end {@code a} may follow. */
    private After before(Node part, After a, Rows rows, Tree t) {
      if (part.crossing != Crossing.NOTHING || a.crossing != Crossing.NOTHING) {
        meter.step(part.crossing.states.length + a.crossing.states.length);
      }
      if (!part.empty) {
        int row = rows.add();
        rows.merge(row, t.firsts, part.first);
        return new After(row, part.crossing, false, NONE);
      }
      Crossing through = part.emptyTags == NONE ? a.crossing : sequences.prefix(part.emptyTags, rows, a.row, a.crossing);
      int row = a.row;
      if (part.kind != EMPTY) {
        row = rows.add();
        rows.merge(row, rows, a.row);
        rows.merge(row, t.firsts, part.first);
      }
      return new After(row, part.crossing.and(through), a.ends, a.ends ? sequences.join(part.emptyTags, a.tags) : NONE);
    }

    // ── Ambiguity ──

    /**
     * The masked pair search of §9.6 (the note's third part): which states some text reaches
     * together, as rows. From each pair (p, q), started at (start, start), the new pairs are (x, y)
     * for x in T(p) and y in T(q) that read a common character. They don't depend on p, so the rows
     * {@code taken[q]} and {@code seen[x]} make each row (x, q) taken once and each pair found once:
     * at most 2(P + 1)² row operations. Two different states that lead into one, tested for every
     * pair, or that may both end the text, are two readings: every position reads some character and
     * reaches the end.
     */
    Rows search(Alphabet alphabet, List<int[]> sets, int[] reads) throws Ambiguous {
      int states = follow.length;
      int words = alphabet.words;
      // Per set, the row of the states whose sets meet it: those that read one of its groups.
      Rows meets = new Rows(sets.size(), states);
      int[] last = new int[sets.size()];
      meter.step(alphabet.count());
      for (int g = 1; g < alphabet.count(); g++) {
        for (int w = 0; w < words; w++) {
          for (long b = alphabet.rows[g * words + w]; b != 0; b &= b - 1) {
            int set = reads[(w << 6 | Long.numberOfTrailingZeros(b)) - 1];
            if (last[set] != g) {
              last[set] = g;
              meter.step(1);
              for (int k = 0; k < words; k++) {
                meets.bits[set * words + k] |= alphabet.rows[g * words + k];
              }
            }
          }
        }
      }
      long[] taken = new long[states * words];
      Rows seen = new Rows(states, states);
      int[] pairs = new int[96]; // x, y, and the pair they were found from
      int found = 1;
      long steps = 0; // a pair or an x taken each, counted a few thousand at a time
      for (int i = 0; i < found; i++) {
        steps++;
        if (steps >= 4096) {
          meter.step(steps);
          steps = 0;
        }
        int p = pairs[3 * i];
        int q = pairs[3 * i + 1];
        Follow fp = follow[p];
        Follow fq = follow[q];
        long[] tp = fp.targets();
        long[] tq = fq.targets();
        for (int w = Math.max(fp.from(), fq.from()), end = Math.min(fp.to(), fq.to()); p != q && w < end; w++) {
          if ((tp[w] & tq[w]) != 0) {
            throw new Ambiguous(text(pairs, i, w << 6 | Long.numberOfTrailingZeros(tp[w] & tq[w]), sets, reads));
          }
        }
        for (int w = fp.from(); w < fp.to(); w++) {
          long xs = tp[w] & ~taken[q * words + w];
          taken[q * words + w] |= xs;
          steps += Long.bitCount(xs);
          for (; xs != 0; xs &= xs - 1) {
            int x = w << 6 | Long.numberOfTrailingZeros(xs);
            int meet = reads[x - 1] * words;
            for (int v = fq.from(); v < fq.to(); v++) {
              long ys = tq[v] & meets.bits[meet + v] & ~seen.bits[x * words + v];
              for (; ys != 0; ys &= ys - 1) {
                int y = v << 6 | Long.numberOfTrailingZeros(ys);
                seen.set(x, y);
                seen.set(y, x);
                if (3 * found == pairs.length) {
                  pairs = Arrays.copyOf(pairs, 2 * pairs.length);
                }
                pairs[3 * found] = x;
                pairs[3 * found + 1] = y;
                pairs[3 * found++ + 2] = i;
                if (x != y && finals[x] != RuleAutomaton.ENDLESS && finals[y] != RuleAutomaton.ENDLESS) {
                  throw new Ambiguous(text(pairs, found - 1, 0, sets, reads));
                }
              }
            }
          }
        }
      }
      meter.step(steps);
      return seen;
    }

    /**
     * How a text with two readings begins: characters that the pairs up to {@code at} read, then, if
     * their paths meet there, one of the state {@code meet} and of a shortest way on to an end.
     */
    private String text(int[] pairs, int at, int meet, List<int[]> sets, int[] reads) {
      ArrayDeque<Integer> cps = new ArrayDeque<>();
      for (int i = at; i > 0; i = pairs[3 * i + 2]) {
        cps.addFirst(common(sets.get(reads[pairs[3 * i] - 1]), sets.get(reads[pairs[3 * i + 1] - 1])));
      }
      if (meet > 0) {
        int[] back = new int[follow.length];
        ArrayDeque<Integer> queue = new ArrayDeque<>(List.of(meet));
        back[meet] = -1;
        while (finals[queue.getFirst()] == RuleAutomaton.ENDLESS) {
          int p = queue.poll();
          for (int w = 0; w < follow[p].targets().length; w++) {
            for (long b = follow[p].targets()[w]; b != 0; b &= b - 1) {
              int to = w << 6 | Long.numberOfTrailingZeros(b);
              if (back[to] == 0) {
                back[to] = p;
                queue.add(to);
              }
            }
          }
        }
        List<Integer> way = new ArrayList<>();
        for (int s = queue.getFirst(); s > 0; s = back[s]) {
          way.add(sets.get(reads[s - 1])[0]);
        }
        for (int k = way.size() - 1; k >= 0; k--) {
          cps.addLast(way.get(k));
        }
      }
      StringBuilder b = new StringBuilder();
      cps.stream().limit(48).forEach(b::appendCodePoint);
      return b.toString();
    }

    /** The first character of two sets that meet. */
    private static int common(int[] a, int[] b) {
      int i = 0;
      int j = 0;
      while (Math.max(a[i], b[j]) > Math.min(a[i + 1], b[j + 1])) {
        if (a[i + 1] < b[j + 1]) {
          i += 2;
        } else {
          j += 2;
        }
      }
      return Math.max(a[i], b[j]);
    }
  }

  // ── Width ──

  /**
   * The degeneracy of the graph whose rows these are (§7.5): a vertex with the fewest neighbours left
   * is taken away, again and again, and the largest number of neighbours any had then is given.
   */
  private int degeneracy(Rows rows) {
    int n = rows.count;
    int words = rows.words;
    long[] left = new long[words];
    Arrays.fill(left, -1);
    int[] degree = new int[n];
    // The vertices left of each degree, as lists linked both ways; n + d is the head of that of degree d.
    int[] next = new int[2 * n + 1];
    int[] previous = new int[2 * n + 1];
    for (int head = n; head < next.length; head++) {
      next[head] = previous[head] = head;
    }
    long steps = n;
    for (int v = 0; v < n; v++) {
      for (int w = 0; w < words; w++) {
        degree[v] += Long.bitCount(rows.bits[v * words + w]);
      }
      degree[v] -= rows.has(v, v) ? 1 : 0;
      steps += degree[v];
      link(v, n + degree[v], next, previous);
    }
    meter.step(steps);
    int most = 0;
    for (int d = 0, taken = 0; taken < n; taken++) {
      while (next[n + d] == n + d) {
        d++;
      }
      int v = next[n + d];
      unlink(v, next, previous);
      most = Math.max(most, d);
      left[v / 64] &= ~(1L << v);
      for (int w = 0; w < words; w++) {
        for (long b = rows.bits[v * words + w] & left[w]; b != 0; b &= b - 1) {
          int u = w << 6 | Long.numberOfTrailingZeros(b);
          unlink(u, next, previous);
          link(u, n + --degree[u], next, previous);
        }
      }
      d = Math.max(0, d - 1);
    }
    return most;
  }

  private static void link(int v, int head, int[] next, int[] previous) {
    next[v] = next[head];
    previous[v] = head;
    previous[next[head]] = v;
    next[head] = v;
  }

  private static void unlink(int v, int[] next, int[] previous) {
    next[previous[v]] = next[v];
    previous[next[v]] = previous[v];
  }
}
