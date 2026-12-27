package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** What {@link Sources#read} reads of a schema's files, and how often (spec §13.3, "Files and limits"). */
class SourcesLimitTest {
  @TempDir Path dir;

  private Path write(String name, String text) throws IOException {
    Path file = dir.resolve(name + ".schema.haus");
    Files.createDirectories(file.getParent());
    return Files.writeString(file, text);
  }

  /** {@code import ./f0 (T0)}, … for the files from {@code from} to {@code to}, not included. */
  private static String imports(int from, int to) {
    return IntStream.range(from, to).mapToObj(i -> "import ./f" + i + " (T" + i + ")\n").collect(Collectors.joining());
  }

  private static long read(Sources s) {
    return s.relative.values().stream().filter(r -> r instanceof SchemaFiles.Source).map(r -> ((SchemaFiles.Source) r).path)
        .distinct().count();
  }

  private static HausException fails(ErrorCode code, Sources s) {
    HausException e = assertThrows(HausException.class, () -> Schema.compile(s));
    assertEquals(code, e.code(), e.getMessage());
    return e;
  }

  @Test
  void readingStopsAtTheMostFiles() throws IOException {
    for (int i = 0; i < 400; i++) {
      write("f" + i, "type T" + i + " = Int\n");
    }
    Sources all = Sources.read(write("ok", imports(0, 255) + "type Root = T0\n"));
    assertEquals(255, read(all));
    Schema.compile(all);

    Sources many = Sources.read(write("many", imports(0, 400) + "type Root = T0\n"));
    assertEquals(255, read(many), "256 with the entry file");
    HausException e = fails(ErrorCode.TOO_MANY_FILES, many);
    assertEquals(256, e.line(), "at the import of the first file too many");

    // Files that can't be used count as well: each is read, and held no longer than its error.
    for (int i = 0; i < 400; i++) {
      Files.write(dir.resolve("f" + i + ".schema.haus"), new byte[] {(byte) 0xFF});
    }
    Sources invalid = Sources.read(dir.resolve("many.schema.haus"));
    assertEquals(255 + 1, invalid.relative.size(), "the error of each, and why reading stopped");
    fails(ErrorCode.INVALID_UTF8, invalid);
  }

  /** A type and a comment, 1 MiB together. */
  private static String large(String type) {
    String text = "type " + type + " = Int\n//";
    return text + "x".repeat(SchemaFiles.MAX_FILE - text.length());
  }

  /** At most 16 MiB of files together, read or given, the packages' included. */
  @Test
  void theTextsOfABuildAreCountedTogether() throws IOException {
    for (int i = 0; i < 17; i++) {
      write("f" + i, large("T" + i));
    }
    // The entry file is some bytes of the 16 MiB: the 16th file is one too many, and isn't read.
    Sources read = Sources.read(write("a", imports(0, 17) + "type Root = T0\n"));
    assertEquals(15, read(read));
    HausException e = fails(ErrorCode.TOO_MANY_FILES, read);
    assertEquals(16, e.line());
    assertTrue(e.reason().contains("16777216 bytes together"), e.reason());
    Schema.compile(Sources.read(write("b", imports(0, 15) + "type Root = T0\n")));

    // Values count too, whether they are imported or not, and a package given twice counts once.
    HausPackage[] packages = new HausPackage[16];
    for (int i = 0; i < 16; i++) {
      packages[i] = HausPackage.of("{ name: \"@acme/p" + i + "\", version: \"1.0.0\" }", large("T"));
    }
    Sources given = Sources.of("import @acme/p0 (T)\ntype Root = T\n");
    fails(ErrorCode.TOO_MANY_FILES, given.withPackage(packages));
    Schema.compile(given.withPackages(java.util.List.of(packages).subList(0, 15)).withPackage(packages[0]));

    Path folder = Files.createDirectory(dir.resolve("packages"));
    for (int i = 0; i < 16; i++) {
      Path p = Files.createDirectory(folder.resolve("p" + i));
      Files.writeString(p.resolve("package.haus"), "{ name: \"@acme/p" + i + "\", version: \"1.0.0\" }");
      Files.writeString(p.resolve("schema.haus"), large("T"));
    }
    assertEquals(ErrorCode.TOO_MANY_FILES, assertThrows(HausException.class, () -> HausPackage.readFolder(folder)).code());
  }

  @Test
  void theEntriesListedAreCountedTogether() throws IOException {
    write("sub/f0", "type T0 = Int\n");
    String entry = write("a", "type Root = Int\n").toString();
    for (int left : new int[] {3, 2}) { // sub and a.schema.haus, then f0.schema.haus
      SchemaFiles files = new SchemaFiles();
      files.entries = SchemaFiles.MAX_ENTRIES - left;
      String real = files.rootSource(entry)[0];
      if (left == 3) {
        files.openRelative("./sub/f0", real);
      } else {
        assertEquals(ErrorCode.TOO_MANY_FILES,
            assertThrows(HausException.class, () -> files.openRelative("./sub/f0", real)).code());
      }
    }
  }

  /** The checks before a file is opened come first (spec §13.3, packages.relative.check-order), also past the limit. */
  @Test
  void theOtherChecksComeBeforeTheLimit() throws IOException {
    for (int i = 0; i < 255; i++) {
      write("f" + i, "type T" + i + " = Int\n");
    }
    write("pkg/x", "type X = Int\n");
    Files.writeString(dir.resolve("pkg/package.haus"), "{ name: \"@acme/x\", version: \"1.0.0\" }");
    write("late", "type T = Int\n");
    String full = imports(0, 255);
    fails(ErrorCode.IMPORT_OUTSIDE_ROOT, Sources.read(write("a", full + "import ../out (T)\nimport ./late (T)\n")));
    fails(ErrorCode.IMPORT_NOT_FOUND, Sources.read(write("b", full + "import ./missing (T)\nimport ./late (T)\n")));
    fails(ErrorCode.PACKAGE_PATH, Sources.read(write("c", full + "import ./pkg/x (X)\nimport ./late (T)\n")));
    fails(ErrorCode.TOO_MANY_FILES, Sources.read(write("d", full + "import ./late (T)\nimport ../out (T)\n")));
    // Before the file is opened: neither of these could be read.
    write("large", " ".repeat(SchemaFiles.MAX_FILE + 1));
    Files.createDirectory(dir.resolve("folder.schema.haus"));
    for (String name : new String[] {"large", "folder"}) {
      Sources s = Sources.read(write("e", full + "import ./" + name + " (T)\ntype Root = Int\n"));
      fails(ErrorCode.TOO_MANY_FILES, s);
      assertEquals(255, read(s));
    }
  }

  /** A standard module is built in and none of the 256 files, and a file read already is found at the limit. */
  @Test
  void standardModulesAreNoFiles() throws IOException {
    for (int i = 0; i < 255; i++) {
      write("f" + i, "type T" + i + " = Int\ntype U" + i + " = Int\n");
    }
    String uuid = "import std/uuid (Uuid)\n";
    Schema.compile(Sources.read(write("a", uuid + imports(0, 255) + "import ./f0 (U0)\ntype Root = Uuid\n")));
    Schema.compile(Sources.read(write("b", imports(0, 255) + uuid + "type Root = Uuid\n")));
  }

  /** A file many files import is held once, not once for each. */
  @Test
  void aFileIsHeldOnce() throws IOException {
    write("f0", "type T0 = Int\n");
    write("f1", "import ./f0 (T0)\ntype T1 = T0\n");
    Sources s = Sources.read(write("a", imports(0, 2) + "type Root = T1\n"));
    String root = dir.toRealPath().toString();
    Object first = s.relative.get(SchemaFiles.relKey(Path.of(root, "a.schema.haus").toString(), "./f0"));
    assertTrue(first instanceof SchemaFiles.Source);
    assertSame(first, s.relative.get(SchemaFiles.relKey(Path.of(root, "f1.schema.haus").toString(), "./f0")));
  }

  /**
   * A directory is listed once for a build, not once for each name of each import, which takes time
   * in imports × entries: a file put there after the first import isn't found.
   */
  @Test
  void aDirectoryIsListedOnce() throws IOException {
    write("sub/f0", "type T0 = Int\n");
    SchemaFiles files = new SchemaFiles();
    String entry = files.rootSource(write("a", "type Root = Int\n").toString())[0];
    assertEquals("type T0 = Int\n", files.openRelative("./sub/f0", entry).text);
    write("f1", "type T1 = Int\n");
    write("sub/f1", "type T1 = Int\n");
    for (String module : new String[] {"./f1", "./sub/f1"}) {
      assertEquals(ErrorCode.IMPORT_NOT_FOUND,
          assertThrows(HausException.class, () -> files.openRelative(module, entry)).code());
    }
  }

  /** Writing a field that a closed record doesn't list is an error, as reading it is (spec §15, "Encoding"). */
  @Test
  void anUnlistedFieldIsNotWritten() {
    Schema schema = Schema.parse("""
        type Base = { id: Int }
        type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
        type V = < K closed { a: Int } | O { a: Int } >
        type O = { id: Int }
        """);
    DecodeOptions reveal = DecodeOptions.DEFAULT.withRevealSecrets(true);
    String[][] cases = {
      {"C", "{ id: 1, extra: 2 }", "unknown-field", "$.extra"},
      {"C", "{ id: 1, inner: { a: 1, extra: 2 } }", "unknown-field", "$.inner.extra"},
      {"V", "K { a: 1, extra: 2 }", "unknown-field", "$.extra"},
      {"C", "{ id: 1, k: { a: 1, hunter2: 2 } }", "invalid-secret", "$.k"},
    };
    for (String[] c : cases) {
      SchemaType type = schema.type(c[0]);
      Value v = Haus.parse(c[1]);
      for (HausException e : new HausException[] {
          assertThrows(HausException.class, () -> type.encode(v, reveal)),
          assertThrows(HausException.class, () -> type.toJson(v, reveal))}) {
        assertEquals(c[2] + " " + c[3], e.code().code() + " " + e.path(), c[1]);
        assertTrue(!e.getMessage().contains("hunter2"), e.getMessage());
      }
    }
    assertEquals(Haus.parse("{ id: 1 }"), schema.type("O").encode(Haus.parse("{ id: 1, extra: 2 }")));
    assertEquals(Haus.parse("O { a: 1 }"), schema.type("V").encode(Haus.parse("O { a: 1, extra: 2 }")));
  }

  /** A schema's text given in code has the limit of a file, in UTF-8 bytes (spec §13.3). */
  @Test
  void aTextHasAtMost1MiB() {
    String text = "type A = Int //";
    int rest = SchemaFiles.MAX_FILE - text.length();
    String fits = text + "x".repeat(rest);
    Schema.parse(fits);
    Schema.parse(Source.utf8(fits));
    for (String over : new String[] {fits + "x", text + "\u00e9".repeat(rest / 2) + "xx"}) {
      assertEquals(ErrorCode.FILE_TOO_LARGE, assertThrows(HausException.class, () -> Schema.parse(over)).code());
      assertEquals(ErrorCode.FILE_TOO_LARGE,
          assertThrows(HausException.class, () -> Schema.parse(Source.utf8(over))).code());
    }
  }
}
