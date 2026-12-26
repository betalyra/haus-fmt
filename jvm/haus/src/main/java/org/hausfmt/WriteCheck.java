package org.hausfmt;

/** Byte strings as the writers write them. */
final class WriteCheck {
  private WriteCheck() {}

  private static final char[] LOWER_HEX = "0123456789abcdef".toCharArray();

  /** Appends the bytes from {@code from} up to {@code to} as lowercase hex, two digits per byte. */
  static void appendHex(StringBuilder b, byte[] bytes, int from, int to) {
    for (int i = from; i < to; i++) {
      b.append(LOWER_HEX[bytes[i] >> 4 & 0xF]).append(LOWER_HEX[bytes[i] & 0xF]);
    }
  }
}
