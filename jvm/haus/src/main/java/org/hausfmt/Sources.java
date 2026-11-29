package org.hausfmt;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * What a schema is compiled from (spec/packages.md §2, "Reading is separate from compiling"): the
 * schema file the build starts from, the files its relative imports reach, and the packages the
 * program gives. {@link #read(Path)} reads the files, under every file rule of spec §13.3; {@link
 * #of(String)} and {@link #of(String, Map)} take text the program has from anywhere; {@link
 * Schema#compile} takes the sources and reads nothing.
 *
 * <pre>{@code
 * Schema schema = Schema.compile(Sources.read(Path.of("order.schema.haus"))
 *     .withPackage(SchemaPackage.read(Path.of("vendor/acme")).shapeOnly()));
 * }</pre>
 *
 * <p>Immutable and safe for concurrent use: the {@code with…} methods return new sources.
 */
public final class Sources {
  /** The entry file's text. */
  final String text;
  /** The entry file: its real path, or its name among plain data; null for text alone. */
  final String entry;
  /** The build's root, a real path; null for text and for plain data. */
  final String root;
  /** The entry file as messages show it; null for text alone. */
  final String shownEntry;
  /** The result of each relative import the files read reach, by {@link SchemaFiles#relKey}. */
  final Map<String, Object> relative;
  /** The entry's package, if it is a package's schema.haus (or why its manifest can't be read). */
  final Object entryPackage;
  /** The files of plain data, by their paths from the root; null for files read. */
  final Map<String, String> virtual;
  final List<SchemaPackage> packages;
  final String id;
  final String project;
  final String projectDir;
  final boolean withoutAttributes;

  private Sources(String text, String entry, String root, String shownEntry, Map<String, Object> relative,
      Object entryPackage, Map<String, String> virtual, List<SchemaPackage> packages, String id, String project,
      String projectDir, boolean withoutAttributes) {
    this.text = text;
    this.entry = entry;
    this.root = root;
    this.shownEntry = shownEntry;
    this.relative = relative;
    this.entryPackage = entryPackage;
    this.virtual = virtual;
    this.packages = packages;
    this.id = id;
    this.project = project;
    this.projectDir = projectDir;
    this.withoutAttributes = withoutAttributes;
  }

  // ── reading and making sources ──

  /**
   * Reads the schema file at {@code file} (read at its real path, a regular file) and the files
   * its relative imports reach, inside the build's root, the directory of the file's real path
   * (spec §13.3): names spelled as their directories list them, no symbolic links on the way,
   * regular files within their limits, no file in a package's directory, at most 256 files. An
   * error in the entry file is thrown now; one in a file it imports is reported by {@link
   * Schema#compile} at the import, with its place in that file. Messages show paths relative to
   * the root. The imports of packages are not looked at: the compile resolves them with the
   * packages given.
   *
   * <p>Every file read is a regular file, opened without following a link at its last name; the
   * type is checked just before the open, as Java can't open a file without blocking, so a file
   * swapped for a FIFO in between can block the read (only someone who may write to the schema's
   * directories can do that).
   *
   * @throws HausException if the entry file can't be read
   */
  public static Sources read(Path file) {
    return read(file, null);
  }

  /** {@link #read(Path)} of a path given as text. */
  public static Sources read(String file) {
    return read(Path.of(file));
  }

  /**
   * {@link #read(Path)} with the build's root (spec §13.3, "The root"): a directory that contains
   * {@code file}, which relative imports never leave ({@code import-outside-root}), such as a
   * repository's schema directory whose files share files across folders; a relative one is from
   * the directory of the file's real path. A root that doesn't contain the file is {@code
   * import-outside-root}. Null: that directory.
   */
  public static Sources read(Path file, Path root) {
    SchemaFiles files = new SchemaFiles();
    String[] entry = files.rootSource(Objects.requireNonNull(file, "file").toString(), root == null ? null : root.toString());
    Object entryPackage;
    try {
      entryPackage = files.packageOfFile(entry[0]);
    } catch (HausException e) {
      entryPackage = e;
    }
    Map<String, Object> relative = new HashMap<>();
    walk(files, entry[1], entry[0], relative);
    return new Sources(entry[1], entry[0], files.root(), files.entry(), Collections.unmodifiableMap(relative),
        entryPackage, null, List.of(), null, null, null, false);
  }

  /**
   * Reads every file the relative imports of the file at {@code path} reach, once each, and notes
   * what each import gave: the file, or the error the compile reports at the import. A file that
   * doesn't parse is the compile's to report.
   */
  private static void walk(SchemaFiles files, String text, String path, Map<String, Object> relative) {
    Set<String> seen = new HashSet<>(Set.of(path));
    ArrayDeque<String[]> queue = new ArrayDeque<>();
    queue.add(new String[] {path, text});
    while (!queue.isEmpty()) {
      String[] next = queue.poll();
      SchemaSyntax.File f;
      try {
        f = SchemaSyntax.parseFile(next[1]);
      } catch (RuntimeException e) {
        continue;
      }
      for (SchemaSyntax.ImportDecl imp : f.imports) {
        String module = imp.module;
        String key = SchemaFiles.relKey(next[0], module);
        if (!(module.startsWith("./") || module.startsWith("../")) || relative.containsKey(key)) {
          continue;
        }
        try {
          SchemaFiles.Source src = files.openRelative(module, next[0]);
          relative.put(key, src);
          // Past the most files a build reads, the compile stops with too-many-files.
          if (seen.add(src.path) && seen.size() <= SchemaFiles.MAX_FILES + 1) {
            queue.add(new String[] {src.path, src.text});
          }
        } catch (HausException e) {
          relative.put(key, e);
        }
      }
    }
  }

  /**
   * The schema text alone: its relative imports fail with {@code import-unavailable}, as it has no
   * place among files; the packages it imports are the official ones and those given.
   */
  public static Sources of(String text) {
    Source.checkSurrogates(Objects.requireNonNull(text, "text")); // no UTF-8 form: invalid-utf8, as in a file
    return new Sources(text, null, null, null, Map.of(), null, null, List.of(), null, null, null, false);
  }

  /** {@link #of(String)} of UTF-8 bytes; invalid UTF-8 is {@code invalid-utf8}. */
  public static Sources of(byte[] text) {
    org.hausfmt.Source src = new org.hausfmt.Source(text);
    try {
      src.checkUtf8();
    } catch (SyntaxError e) {
      throw src.error(e);
    }
    return of(Scan.utf8(text, 0, text.length));
  }

  /**
   * Schema files of plain data (spec/packages.md §2), from wherever the program has them: their
   * texts by their paths, {@code /}-separated and relative to the root ({@code order.schema.haus},
   * {@code common/money.schema.haus}); {@code entry} names the file the build starts from. Relative
   * imports resolve among them by the names they spell, never above the root ({@code
   * import-outside-root}); no file rule applies, as there are no files.
   *
   * @throws IllegalArgumentException if a path isn't a schema file's relative path, or {@code entry}
   *     is none of them
   * @throws HausException {@code file-too-large} for a text over 1 MiB
   */
  public static Sources of(String entry, Map<String, String> files) {
    Map<String, String> virtual = new HashMap<>();
    for (Map.Entry<String, String> e : files.entrySet()) {
      String name = e.getKey();
      List<String> parts = Arrays.asList(name.split("/", -1));
      if (!name.endsWith(SchemaFiles.EXTENSION) || parts.contains("") || parts.contains(".") || parts.contains("..")) {
        throw new IllegalArgumentException(Quoting.forMessage(name)
            + " is not the path of a schema file relative to the root (a/b" + SchemaFiles.EXTENSION + ")");
      }
      int size = Source.utf8(e.getValue()).length;
      if (size > SchemaFiles.MAX_FILE) {
        throw HausException.of(ErrorCode.FILE_TOO_LARGE, SchemaFiles.shown(name) + " has " + size
            + " bytes, more than 1 MiB");
      }
      Source.checkSurrogates(e.getValue());
      virtual.put(name, e.getValue());
    }
    String text = virtual.get(entry);
    if (text == null) {
      throw new IllegalArgumentException("the entry file " + Quoting.forMessage(entry) + " is not among the files");
    }
    return new Sources(text, entry, null, entry, Map.of(), null, Map.copyOf(virtual), List.of(), null, null, null, false);
  }

  // ── what goes with them ──

  /**
   * These sources with packages (spec/packages.md §2): values, bundles with the packages they
   * hold, and packages read from directories or folders. The official packages are built in and
   * need not be given.
   */
  public Sources withPackage(SchemaPackage... more) {
    return withPackages(Arrays.asList(more));
  }

  /** {@link #withPackage} of a collection, such as {@link SchemaPackage#readFolder}'s. */
  public Sources withPackages(Collection<SchemaPackage> more) {
    List<SchemaPackage> all = new ArrayList<>(packages);
    for (SchemaPackage p : more) {
      all.add(Objects.requireNonNull(p, "package"));
    }
    return new Sources(text, entry, root, shownEntry, relative, entryPackage, virtual, List.copyOf(all), id, project,
        projectDir, withoutAttributes);
  }

  /**
   * These sources with the entry file's id, for the ids of its types ({@code shop/order} gives
   * {@code shop/order#Order}). Default: from its manifest for a package's schema.haus, else from
   * its path.
   */
  public Sources withId(String value) {
    return new Sources(text, entry, root, shownEntry, relative, entryPackage, virtual, packages, value, project,
        projectDir, withoutAttributes);
  }

  /**
   * These sources with the ids of files outside packages: project {@code shop} and directory
   * {@code dir} give {@code dir/src/common.schema.haus} the id {@code shop/src/common}. A file's id
   * never has the form of a package's, {@code @org/name@N}: one that would start with {@code @}
   * gets {@code ./} in front. Default: the path from the entry file's directory.
   */
  public Sources withProject(String name, Path dir) {
    String real = dir.toString();
    try {
      real = SchemaFiles.realPath(real);
    } catch (IOException | RuntimeException e) {
      // the directory as given
    }
    return new Sources(text, entry, root, shownEntry, relative, entryPackage, virtual, packages, id,
        Objects.requireNonNull(name, "name"), real, withoutAttributes);
  }

  /**
   * These sources, leaving out the attributes of every file, as if they weren't written: decoding
   * is the same (spec §15). For tests of that.
   */
  public Sources withoutAttributes() {
    return new Sources(text, entry, root, shownEntry, relative, entryPackage, virtual, packages, id, project, projectDir,
        true);
  }

  /** The file the sources start from, as messages show it; empty for text alone. */
  public Optional<String> entry() {
    return Optional.ofNullable(shownEntry);
  }

  /** The packages given. */
  public List<SchemaPackage> packages() {
    return packages;
  }
}
