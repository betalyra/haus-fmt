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
    assertEquals(255, invalid.relative.size());
    fails(ErrorCode.INVALID_UTF8, invalid);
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
}
