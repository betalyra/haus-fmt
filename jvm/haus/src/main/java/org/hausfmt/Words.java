package org.hausfmt;

import java.nio.ByteBuffer;

/**
 * The keys and tags of a text, which mostly come again and again: one read before is given out as
 * the same string, and a tag without payload as the same value. It remembers one word a slot, the
 * last one read, so a word costs the same whatever the text holds.
 */
final class Words {
  private static final int MOST_SLOTS = 1024;
  /** The bytes of text for each slot: a short text has few words. */
  private static final int BYTES_PER_SLOT = 32;
  /** The shortest text whose words are remembered: in a shorter one, few come again. */
  private static final int SHORTEST_TEXT = 1024;

  /** The longest word that is remembered; a longer one is rare. */
  private static final int LONGEST = 40;

  private final byte[] text;
  /** {@link #text}, to read eight bytes at a time. */
  private final ByteBuffer eight;

  private final String[] words;
  /** Where the word of each slot stands in the text. */
  private final int[] places;
  /** The tag without payload of each slot; made for the first one. */
  private Value.Variant[] tags;

  private Words(byte[] text, int slots) {
    this.text = text;
    this.eight = ByteBuffer.wrap(text);
    this.words = new String[slots];
    this.places = new int[slots];
  }

  /** For the words of {@code text[from..end)}; null if it is short. */
  static Words of(byte[] text, int from, int end) {
    int length = end - from;
    return length < SHORTEST_TEXT ? null
        : new Words(text, Integer.highestOneBit(Math.min(MOST_SLOTS, length / BYTES_PER_SLOT)));
  }

  /** The word {@code text[from..to)}. */
  String word(int from, int to) {
    return to - from > LONGEST ? Scan.ascii(text, from, to) : words[slotOf(from, to)];
  }

  /** The tag {@code text[from..to)} as a value without payload. */
  Value.Variant bareTag(int from, int to) {
    if (to - from > LONGEST) {
      return bare(Scan.ascii(text, from, to));
    }
    int slot = slotOf(from, to);
    if (tags == null) {
      tags = new Value.Variant[words.length];
    }
    if (tags[slot] == null || tags[slot].tag() != words[slot]) {
      tags[slot] = bare(words[slot]);
    }
    return tags[slot];
  }

  private static final Value[] NO_ARGS = new Value[0];

  /** A tag without payload; they share their arguments, as an empty array never changes. */
  static Value.Variant bare(String tag) {
    return new Value.Variant(tag, NO_ARGS, 0);
  }

  /** The slot that holds the word, put there if another one or none was. */
  private int slotOf(int from, int to) {
    int length = to - from;
    int hash = ((text[from] * 31 + text[from + length / 2]) * 31 + text[to - 1]) * 31 + length;
    int slot = (hash ^ hash >>> 7) & words.length - 1;
    String known = words[slot];
    if (known == null || known.length() != length || !same(places[slot], from, length)) {
      words[slot] = Scan.ascii(text, from, to);
      places[slot] = from;
    }
    return slot;
  }

  private boolean same(int a, int b, int length) {
    int i = 0;
    for (; i + 8 <= length; i += 8) {
      if (eight.getLong(a + i) != eight.getLong(b + i)) {
        return false;
      }
    }
    for (; i < length; i++) {
      if (text[a + i] != text[b + i]) {
        return false;
      }
    }
    return true;
  }
}
