package org.hausfmt;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The position automaton of a pattern (spec/rules.md §5.5, §9.6), Glushkov's, with the tags of
 * captures and of the uses of named patterns with conditions crossed on its edges: state 0 is the
 * start, states 1… are the positions, each reading one character of its set. {@link RuleExpansion}
 * builds it and proves it unambiguous, so at most one path enters each state, and at most as many
 * paths live at once as the pattern is wide (§7.5).
 *
 * <p>Characters are grouped by the positions that read them. A state from where each group leads to
 * one state at most takes a step by a look-up in a table. From another one, the targets that read a
 * character are where two rows of bits meet: those that may follow the state, and those that read the
 * group, never found by trying each edge. No pattern within the load budget has more than 2,888
 * positions, so that is at most 46 words.
 */
final class RuleAutomaton {
  /** The most steps a table has: above it, every step looks through rows. */
  private static final int MAX_STEPS = 1 << 18;

  /** The characters, grouped by the positions that read them. */
  static final class Alphabet {
    /** Per ASCII character, its group; group 0 is read by none. */
    private final byte[] ascii = new byte[128];
    /** Where the group changes, from code point 128 on, and to which. */
    private final int[] changes;
    private final int[] groups;
    /** Per group, the row of the states that read it. */
    final long[] rows;
    final int words;

    /** For positions that read the sets {@code sets[reads[p]]}, state {@code p + 1} being position p. */
    Alphabet(List<int[]> sets, int[] reads) {
      words = reads.length / 64 + 1;
      int[] bounds = new int[2 + sets.stream().mapToInt(s -> s.length).sum()];
      int n = 1;
      bounds[n++] = 128;
      for (int[] set : sets) {
        for (int i = 0; i < set.length; i += 2) {
          bounds[n++] = set[i];
          bounds[n++] = set[i + 1] + 1;
        }
      }
      bounds = Arrays.stream(bounds).sorted().distinct().toArray();
      // Per piece between two bounds, the row of the states that read it.
      long[] pieces = new long[bounds.length * words];
      int[][] states = new int[sets.size()][];
      int[] count = new int[sets.size()];
      for (int r : reads) {
        count[r]++;
      }
      for (int p = 0; p < reads.length; p++) {
        int s = reads[p];
        states[s] = states[s] == null ? new int[count[s]] : states[s];
        states[s][states[s].length - count[s]--] = p + 1;
      }
      for (int s = 0; s < states.length; s++) {
        int[] set = sets.get(s);
        for (int i = 0; states[s] != null && i < set.length; i += 2) {
          for (int b = Arrays.binarySearch(bounds, set[i]); bounds[b] <= set[i + 1]; b++) {
            for (int state : states[s]) {
              pieces[b * words + state / 64] |= 1L << state;
            }
          }
        }
      }
      Map<Row, Integer> known = new HashMap<>();
      long[] all = new long[pieces.length + words];
      known.put(new Row(all, 0, words), 0);
      int[] of = new int[bounds.length];
      for (int b = 0; b < bounds.length; b++) {
        System.arraycopy(pieces, b * words, all, known.size() * words, words);
        Integer group = known.putIfAbsent(new Row(all, known.size() * words, words), known.size());
        of[b] = group == null ? known.size() - 1 : group;
      }
      rows = Arrays.copyOf(all, known.size() * words);
      int wide = Arrays.binarySearch(bounds, 128);
      for (int c = 0, b = 0; c < 128; c++) {
        b += bounds[b + 1] == c ? 1 : 0;
        ascii[c] = (byte) of[b]; // at most 128 groups start below 128, and they have the first numbers
      }
      changes = Arrays.copyOfRange(bounds, wide, bounds.length);
      groups = Arrays.copyOfRange(of, wide, of.length);
    }

    int count() {
      return rows.length / words;
    }

    /** The group of a code point from 128 on. */
    int wide(int cp) {
      int i = Arrays.binarySearch(changes, cp);
      return groups[i >= 0 ? i : -i - 2];
    }

    int of(int cp) {
      return cp < 128 ? ascii[cp] & 0xff : wide(cp);
    }
  }

  /**
   * {@code words} words of {@code bits}, from {@code at} on, compared by their bits: in order, so that
   * a hash table finds one among many with the same hash, which a schema can choose.
   */
  private record Row(long[] bits, int at, int words) implements Comparable<Row> {
    @Override
    public int compareTo(Row o) {
      return Arrays.compare(bits, at, at + words, o.bits, o.at, o.at + words);
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Row r && Arrays.equals(bits, at, at + words, r.bits, r.at, r.at + words);
    }

    @Override
    public int hashCode() {
      int h = 1;
      for (int i = at; i < at + words; i++) {
        h = 31 * h + Long.hashCode(bits[i]);
      }
      return h;
    }
  }

  /**
   * The states a path may go on to from a state, as a row of bits, and those it crosses tags on the
   * way to, in order, with the numbers of the sequences crossed. The bits are in the words {@code from}
   * to {@code to}, not included: mostly few of a long row. States share them.
   */
  record Follow(long[] targets, int from, int to, int[] crossing, int[] crossed) {
    static Follow of(long[] targets, int[] crossing, int[] crossed) {
      int from = 0;
      int to = targets.length;
      while (to > 0 && targets[to - 1] == 0) {
        to--;
      }
      while (from < to && targets[from] == 0) {
        from++;
      }
      return new Follow(targets, from, to, crossing, crossed);
    }

    /** The number of the tags crossed on the way to {@code state}, plus 1; 0 for none. */
    int crossed(int state) {
      int i = crossing.length == 0 ? -1 : Arrays.binarySearch(crossing, state);
      return i < 0 ? 0 : crossed[i] + 1;
    }
  }

  final int slots;
  private final Alphabet alphabet;
  private final int groups;
  /** Per state, the sequence of tags crossed when the text ends there; {@link #ENDLESS} if it may not. */
  private final int[] finals;
  /** The sequences of tags that are crossed. */
  final Tags tags;
  /**
   * Per state and group, the step from it: the first place of the row of the state it leads to, -1
   * if none, {@link #SPLITS} throughout the row of a state that a character may leave by several ways.
   */
  private final int[] steps;
  /** Beside the steps, the tags crossed, by number, plus 1; null if there are none. */
  private final int[] stepTags;
  /** Per state, what follows it; null if every state has its steps in the table. */
  private final Follow[] follow;

  private static final int SPLITS = -2;

  /** The cells of the table of steps for so many states and groups of characters; 0 if it is too large to have. */
  static long cells(int states, int groups) {
    long cells = (long) states * groups;
    return cells <= MAX_STEPS ? cells : 0;
  }

  /**
   * Sequences of tags, each named by its number: the tag it starts with, the opening (2·slot) or the
   * closing (2·slot + 1) of a slot, and the sequence after that, {@link #NONE} if there is none. They
   * share their ends: in a pattern of n captures that may all read the empty text, n² pairs of
   * positions cross up to 2n tags each.
   */
  record Tags(int[] tag, int[] rest) {
    /** The empty sequence. */
    static final int NONE = -1;
  }

  /** In place of a sequence, at a state where the text may not end. */
  static final int ENDLESS = -2;

  RuleAutomaton(Alphabet alphabet, Follow[] follow, Tags tags, int[] finals, int slots) {
    this.alphabet = alphabet;
    this.groups = alphabet.count();
    this.tags = tags;
    this.finals = finals;
    this.slots = slots;
    int states = follow.length;
    boolean table = cells(states, groups) > 0;
    steps = table ? new int[states * groups] : null;
    stepTags = table && tags.tag.length > 0 ? new int[steps.length] : null;
    boolean splits = !table;
    Map<Follow, Integer> done = new HashMap<>(); // the first state of each follow
    for (int s = 0; table && s < states; s++) {
      Integer same = done.putIfAbsent(follow[s], s);
      if (same != null) {
        System.arraycopy(steps, same * groups, steps, s * groups, groups);
        if (stepTags != null) {
          System.arraycopy(stepTags, same * groups, stepTags, s * groups, groups);
        }
        continue;
      }
      splits |= !steps(follow[s], s * groups);
    }
    this.follow = splits ? follow : null;
  }

  /** Fills the steps of a state, whose row starts at {@code row}: false if a character leads to several. */
  private boolean steps(Follow f, int row) {
    for (int g = 0; g < groups; g++) {
      steps[row + g] = -1;
      for (int w = f.from; w < f.to; w++) {
        long both = f.targets[w] & alphabet.rows[g * alphabet.words + w];
        if (both == 0) {
          continue;
        }
        if (steps[row + g] >= 0 || (both & both - 1) != 0) {
          Arrays.fill(steps, row, row + groups, SPLITS);
          return false;
        }
        int to = w << 6 | Long.numberOfTrailingZeros(both);
        steps[row + g] = to * groups;
        if (stepTags != null) {
          stepTags[row + g] = f.crossed(to);
        }
      }
    }
    return true;
  }

  // ── Matching ──

  /** A place in a text: how many chars and how many characters are before it, as one number. */
  static long place(int chars, int characters) {
    return (long) chars << 32 | characters;
  }

  /** An edge with tags that a path took: the one before it, the sequence of its tags and its place. Paths share them. */
  private record Crossed(Crossed before, int tags, long at) {}

  /**
   * Reads {@code s} once: whether the pattern accepts it. The opening and closing places of each slot
   * go to {@code places}, from {@code base} on, -1 for one that took no part. The steps taken, two for
   * each live path and character (§7.5), are added to {@code meter[0]}.
   */
  boolean match(String s, long[] places, int base, long[] meter) {
    Arrays.fill(places, base, base + 2 * slots, -1);
    int state = 0;
    int i = 0;
    int read = 0;
    int length = s.length();
    int[] live = null;
    int[] next = null;
    Crossed[] paths = null;
    Crossed[] nextPaths = null;
    while (true) {
      // One path, whose steps are in the table.
      int before = read;
      int row = state * groups;
      boolean splits = steps == null;
      while (!splits && i < length) {
        char c = s.charAt(i);
        int cp = c;
        int group;
        if (c < 128) {
          group = alphabet.ascii[c] & 0xff;
        } else {
          cp = s.codePointAt(i);
          group = alphabet.wide(cp);
        }
        int to = steps[row + group];
        if (to < 0) {
          if (to == SPLITS) {
            splits = true;
            continue;
          }
          meter[0] += 2L * (read - before);
          return false;
        }
        if (stepTags != null && stepTags[row + group] != 0) {
          apply(stepTags[row + group] - 1, place(i, read), places, base);
        }
        row = to;
        i += cp > 0xffff ? 2 : 1;
        read++;
      }
      meter[0] += 2L * (read - before);
      state = steps == null ? state : row / groups;
      if (i == length) {
        return end(state, place(i, read), places, base);
      }
      // Several, from here on, until one is left that the table knows.
      if (live == null) {
        live = new int[8];
        next = new int[8];
        paths = new Crossed[8];
        nextPaths = new Crossed[8];
      }
      live[0] = state;
      paths[0] = null;
      int count = 1;
      boolean one = false;
      boolean tagged = tags.tag.length > 0;
      long[] rows = alphabet.rows;
      long taken = 0;
      while (!one && i < length) {
        int cp = s.codePointAt(i);
        int readers = alphabet.of(cp) * alphabet.words;
        int found = 0;
        for (int p = 0; p < count; p++) {
          Follow f = follow[live[p]];
          long[] targets = f.targets;
          for (int w = f.from; w < f.to; w++) {
            for (long both = targets[w] & rows[readers + w]; both != 0; both &= both - 1) {
              if (found == next.length) {
                next = Arrays.copyOf(next, 2 * found);
                nextPaths = Arrays.copyOf(nextPaths, 2 * found);
              }
              int to = w << 6 | Long.numberOfTrailingZeros(both);
              next[found] = to;
              if (tagged) {
                int crossed = f.crossed(to);
                nextPaths[found] = crossed == 0 ? paths[p] : new Crossed(paths[p], crossed - 1, place(i, read));
              }
              found++;
            }
          }
        }
        taken += count + found;
        if (found == 0) {
          meter[0] += taken;
          return false;
        }
        int[] swap = live;
        live = next;
        next = swap;
        Crossed[] swapPaths = paths;
        paths = nextPaths;
        nextPaths = swapPaths;
        count = found;
        i += Character.charCount(cp);
        read++;
        one = count == 1 && steps != null && steps[live[0] * groups] != SPLITS;
      }
      meter[0] += taken;
      int last = one ? 0 : ending(live, count);
      if (last < 0) {
        return false;
      }
      settle(paths[last], places, base);
      state = live[last];
      if (!one) {
        return end(state, place(i, read), places, base);
      }
    }
  }

  /** The path among the first {@code count} of {@code live} that may end the text: one at most; -1 if none. */
  private int ending(int[] live, int count) {
    int p = count - 1;
    while (p >= 0 && finals[live[p]] == ENDLESS) {
      p--;
    }
    return p;
  }

  private boolean end(int state, long at, long[] places, int base) {
    if (finals[state] == ENDLESS) {
      return false;
    }
    apply(finals[state], at, places, base);
    return true;
  }

  /** Applies the tags that a path crossed, the first ones first. */
  private void settle(Crossed path, long[] places, int base) {
    List<Crossed> way = new ArrayList<>();
    for (Crossed c = path; c != null; c = c.before) {
      way.add(c);
    }
    for (int k = way.size() - 1; k >= 0; k--) {
      apply(way.get(k).tags, way.get(k).at, places, base);
    }
  }

  /** Applies the tags of a sequence. */
  private void apply(int sequence, long at, long[] places, int base) {
    for (int s = sequence; s != Tags.NONE; s = tags.rest[s]) {
      places[base + tags.tag[s]] = at;
    }
  }
}
