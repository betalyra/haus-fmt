package org.hausfmt;

/** Checks that a value is within limits (spec §7, §9.8), as {@link Haus#check} documents. */
final class ValueCheck {
  private final Limits lim;
  private final Path path;

  private ValueCheck(Limits lim, Path path) {
    this.lim = lim;
    this.path = path;
  }

  static void check(Value v, Limits lim) {
    HausException e = ValueBuilder.overText(v, lim);
    if (e != null) {
      throw e.withPath("$");
    }
    parts(v, lim, new Path(), 0);
  }

  /**
   * Checks the numbers and the nesting of {@code v}, which stands at {@code path} in {@code depth}
   * containers.
   */
  static void parts(Value v, Limits lim, Path path, int depth) {
    new ValueCheck(lim, path).value(v, depth);
  }

  private void value(Value v, int depth) {
    switch (v.kind()) {
      case NUMBER -> {
        HausException e = Numbers.overLimits(((Value.Number) v).literal(), lim);
        if (e != null) {
          throw path.error(e.code(), e.reason());
        }
      }
      case ARRAY -> {
        enter(depth);
        items(((Value.Array) v).unsafeItems(), depth);
      }
      case RECORD -> {
        enter(depth);
        fields((Value.Record) v, depth);
      }
      case VARIANT -> {
        Value.Variant x = (Value.Variant) v;
        if (x.size() == 0) {
          return;
        }
        enter(depth);
        if (x.payload() != null) {
          fields(x.payload(), depth); // Tag { … }: the record is the payload's one level
        } else {
          items(x.unsafeArgs(), depth);
        }
      }
      default -> { }
    }
  }

  /** Starts a container at {@code depth} (its parent's), one level deeper. */
  private void enter(int depth) {
    if (depth + 1 > lim.maxDepth()) {
      throw path.error(ErrorCode.NESTING_TOO_DEEP, "nesting deeper than the limit of " + lim.maxDepth());
    }
  }

  private void items(Value[] vs, int depth) {
    for (int i = 0; i < vs.length; i++) {
      path.index(i);
      value(vs[i], depth + 1);
      path.pop();
    }
  }

  private void fields(Value.Record r, int depth) {
    for (int i = 0; i < r.size(); i++) {
      path.key(r.keyAt(i));
      value(r.valueAt(i), depth + 1);
      path.pop();
    }
  }
}
