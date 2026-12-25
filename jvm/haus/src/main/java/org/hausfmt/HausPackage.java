package org.hausfmt;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.net.URISyntaxException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicLong;

/**
 * A schema package as a value (spec/packages.md §3): its manifest and its schema text, whose
 * types' rules are written in it in the rule language (§6), and, for a library's bundle, the
 * packages its schema imports ({@link #withDependencies}). A package is given to a schema with
 * {@link Sources#withPackage}; a compile looks for no package anywhere else.
 *
 * <p>Packages come from:
 *
 * <ul>
 *   <li>plain data the program has from anywhere: {@link #of(String, String)};
 *   <li>a directory, a folder of them, or classpath resources (a package inside a library's jar):
 *       {@link #read(Path)}, {@link #readFolder(Path)}, {@link #readResources}. Reading is the only
 *       step that touches files; compiling reads none;
 *   <li>the official packages ({@code @haus-fmt/money}, {@code @haus-fmt/geo} and {@code
 *       @haus-fmt/net}), built into this library: every schema can import them, and nothing
 *       gives them. One with an official package's name given to a compile must be byte for byte
 *       the built-in one ({@code duplicate-package}).
 * </ul>
 *
 * <p>Immutable and safe for concurrent use: the {@code with…} methods return new values.
 *
 * <pre>{@code
 * HausPackage acme = HausPackage.read(Path.of("vendor/acme"));
 * Schema schema = Schema.compile(Sources.read(Path.of("order.schema.haus")).withPackage(acme));
 * }</pre>
 */
public final class HausPackage {
  private static final AtomicLong KEYS = new AtomicLong();

  final SchemaFiles.FoundPackage found;
  /** Its schema.haus, opened: an error is reported when the package is imported. */
  final SchemaFiles.Opened schema;
  /** The path of its schema.haus among the files of a compile: one per package value. */
  final String key;
  /** How messages name it: its directory, relative to a compile's root, or a label. */
  final String label;
  final boolean inFolder;
  /** For a folder's subdirectory that is no package: why. */
  final HausException skipped;
  final List<HausPackage> dependencies;
  final boolean official;
  /** The bytes of its files, read or given, which a compile counts; 0 for one built in. */
  final long bytes;

  private HausPackage(SchemaFiles.FoundPackage found, SchemaFiles.Opened schema, String key, String label,
      boolean inFolder, HausException skipped, List<HausPackage> dependencies, boolean official, long bytes) {
    this.found = found;
    this.schema = schema;
    this.key = key;
    this.label = label;
    this.inFolder = inFolder;
    this.skipped = skipped;
    this.dependencies = dependencies;
    this.official = official;
    this.bytes = bytes;
  }

  private static HausPackage of(SchemaFiles.FoundPackage found, SchemaFiles.Opened schema, String key, String label,
      boolean inFolder, long bytes) {
    return new HausPackage(found, schema, key, label, inFolder, null, List.of(), false, bytes);
  }

  // ── making and reading packages ──

  /**
   * A package of plain data (spec/packages.md §3): the text of its manifest, {@code package.haus},
   * and of its schema, {@code schema.haus}, from wherever the program has them. The manifest is
   * checked now as one read from a directory is (one record with a name and a version, at most 64
   * KiB; the field {@code rules} of packages.md 0.2 when a compile reaches the package), and the
   * schema's size.
   *
   * @throws HausException {@code package-manifest} for an invalid manifest, {@code file-too-large}
   *     for a schema over 1 MiB
   */
  public static HausPackage of(String manifest, String schema) {
    return of(Source.utf8(Objects.requireNonNull(manifest, "manifest")), Source.utf8(Objects.requireNonNull(schema, "schema")));
  }

  /** {@link #of(String, String)} of UTF-8 bytes. */
  public static HausPackage of(byte[] manifest, byte[] schema) {
    SchemaFiles.FoundPackage found = SchemaFiles.manifestOf(manifest.clone(), "a package value");
    if (schema.length > SchemaFiles.MAX_FILE) {
      throw HausException.of(ErrorCode.FILE_TOO_LARGE, "the schema of " + found.manifest.name() + " has "
          + schema.length + " bytes, more than 1 MiB");
    }
    String key = "package-value-" + KEYS.incrementAndGet() + ":" + found.manifest.name() + "/" + SchemaFiles.SCHEMA_FILE;
    return of(found, SchemaFiles.opened(schema.clone(), SchemaFiles.MAX_FILE), key,
        "a package value of " + found.manifest.name(), false, (long) manifest.length + schema.length);
  }

  /**
   * Reads the package in {@code dir} (spec/packages.md §2): its {@code package.haus} and {@code
   * schema.haus}, regular files and not symbolic links ({@code dir} may be one), within their
   * limits and spelled exactly; the version of a {@code package.json} beside the manifest, which
   * must be the manifest's ({@code package-version}). A directory without a manifest is {@code
   * import-not-found}. An error in its schema file is reported when a schema imports it.
   *
   * @throws HausException if the package can't be read
   */
  public static HausPackage read(Path dir) {
    // Messages show the directory relative to the working directory, never absolute (spec §13.3).
    return read(dir, SchemaFiles.givenPath(dir.toString()));
  }

  /** {@link #read(Path)}, its messages naming the package {@code display}. */
  private static HausPackage read(Path dir, String display) {
    String resolved;
    try {
      resolved = SchemaFiles.realPath(dir.toString());
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, SchemaFiles.shown(display) + ": " + SchemaFiles.describe(e));
    }
    return read(resolved, display, false, new SchemaFiles());
  }

  /** The package in the directory {@code resolved} (a real path), read with {@code files}. */
  private static HausPackage read(String resolved, String display, boolean inFolder, SchemaFiles files) {
    long before = files.texts();
    SchemaFiles.PackageFiles read = files.readPackage(resolved, display);
    checkVersion(read.pkg(), files.lenientVersion(resolved), display);
    return of(read.pkg(), read.schema(), Paths.get(resolved, SchemaFiles.SCHEMA_FILE).toString(), null, inFolder,
        files.texts() - before);
  }

  /**
   * Reads the package whose files are the classpath resources {@code prefix/package.haus}, {@code
   * prefix/schema.haus} and, if there, {@code prefix/package.json} of {@code loader}
   * (spec/packages.md §2, a file tree given by code), such as a schema package
   * published inside a library's jar, under the requirements of a directory. A resource that is a
   * file on disk (a class loader over a directory) is read as that directory; a jar holds no links.
   *
   * @param prefix the resources' directory, {@code /}-separated ({@code schemas/orders}); empty
   *     for the class loader's root
   * @throws HausException if the package can't be read: no {@code package.haus} is {@code
   *     import-not-found}
   */
  public static HausPackage readResources(ClassLoader loader, String prefix) {
    Objects.requireNonNull(loader, "loader");
    String p = Objects.requireNonNull(prefix, "prefix");
    while (p.startsWith("/")) {
      p = p.substring(1);
    }
    while (p.endsWith("/")) {
      p = p.substring(0, p.length() - 1);
    }
    SchemaFiles.Resources res = new SchemaFiles.Resources(loader, p);
    URL manifest = res.url(SchemaFiles.MANIFEST_FILE);
    URL dir = manifest != null ? manifest : loader.getResource(p);
    if (dir == null) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND,
          SchemaFiles.shown(res.label()) + " is not a schema package: it has no " + SchemaFiles.MANIFEST_FILE);
    }
    if (dir.getProtocol().equals("file")) {
      Path path;
      try {
        path = Paths.get(dir.toURI());
      } catch (URISyntaxException | IllegalArgumentException e) {
        throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, SchemaFiles.shown(res.label()) + ": it can't be read");
      }
      // Named by its label in messages, not by the absolute path of its file: URL.
      HausPackage pkg = read(manifest != null ? path.getParent() : path, res.label());
      return pkg.withLabel(res.label());
    }
    if (manifest == null) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND,
          SchemaFiles.shown(res.label()) + " is not a schema package: it has no " + SchemaFiles.MANIFEST_FILE);
    }
    SchemaFiles files = new SchemaFiles();
    SchemaFiles.PackageFiles read = files.readPackage(res);
    checkVersion(read.pkg(), files.lenientVersion(res), res.label());
    return of(read.pkg(), read.schema(), read.pkg().dir + SchemaFiles.SCHEMA_FILE, res.label(), false, files.texts());
  }

  /**
   * Reads the packages in {@code folder} (spec/packages.md §2): its subdirectories (or links to
   * directories) that have a {@code package.haus} spelled so, not deeper, each as {@link #read}
   * reads one. A subdirectory whose manifest can't be read, or whose {@code package.json} gives
   * another version, is in the list as a value whose {@link #skipped()} says why: a compile uses
   * no package from it, and names it when an import isn't found, by the last name of the folder's
   * real path and its own ({@code schemas/broken}). A package found in a folder doesn't replace
   * one given by its directory.
   *
   * @throws HausException {@code import-not-found} if the folder can't be read, {@code
   *     too-many-files} if it has more than 4096 entries, or its packages more than 16 MiB of files or
   *     1,048,576 entries together
   */
  public static List<HausPackage> readFolder(Path folder) {
    SchemaFiles files = new SchemaFiles();
    String shownFolder = SchemaFiles.shown(SchemaFiles.givenPath(folder.toString()));
    List<String> dirs = new ArrayList<>();
    int entries = 0;
    Path real;
    try {
      real = Path.of(SchemaFiles.realPath(folder.toString()));
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shownFolder + ": " + SchemaFiles.describe(e));
    }
    Path realName = real.getFileName();
    try (DirectoryStream<Path> listing = Files.newDirectoryStream(real)) {
      for (Path entry : listing) {
        if (++entries > SchemaFiles.MAX_FOLDER_ENTRIES) {
          throw HausException.of(ErrorCode.TOO_MANY_FILES, shownFolder
              + ": the folder of packages has more than " + SchemaFiles.MAX_FOLDER_ENTRIES + " entries");
        }
        if (files.listed(entry.resolve(SchemaFiles.MANIFEST_FILE).toString())) {
          dirs.add(entry.toString());
        }
      }
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shownFolder + ": " + SchemaFiles.describe(e));
    } catch (DirectoryIteratorException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shownFolder + ": " + SchemaFiles.describe(e.getCause()));
    }
    Collections.sort(dirs);
    List<HausPackage> out = new ArrayList<>();
    // Several entries may be links to one directory, whose files are read once (spec §13.3, packages.files.read-once).
    Map<String, HausPackage> byDir = new HashMap<>();
    for (String dir : dirs) {
      Path entryName = Path.of(dir).getFileName();
      String named = realName == null ? entryName.toString() : realName.resolve(entryName).toString();
      try {
        HausPackage p = byDir.computeIfAbsent(SchemaFiles.realPath(dir), resolved -> readInFolder(resolved, named, files));
        out.add(p.skipped == null ? p : skippedDir(named, p.skipped));
      } catch (IOException e) {
        out.add(skippedDir(named, HausException.of(ErrorCode.IMPORT_NOT_FOUND, SchemaFiles.describe(e))));
      }
    }
    return List.copyOf(out);
  }

  /** The package of a folder in the directory {@code resolved} (a real path), or why it is skipped; {@code named} names it in messages. */
  private static HausPackage readInFolder(String resolved, String named, SchemaFiles files) {
    try {
      return read(resolved, named, true, files);
    } catch (HausException e) {
      if (e.code() == ErrorCode.TOO_MANY_FILES) {
        throw e; // of the folder, not of this package
      }
      return skippedDir(named, e);
    }
  }

  private static HausPackage skippedDir(String named, HausException why) {
    return new HausPackage(null, null, null, named, true, why, List.of(), false, 0);
  }

  /**
   * The version check of a package read from files: a package.json beside its manifest, read
   * leniently, that gives another version is {@code package-version} (spec/packages.md §4).
   */
  private static void checkVersion(SchemaFiles.FoundPackage pkg, SchemaFiles.Version version, String shown) {
    Manifest m = pkg.manifest;
    if (version.present() && !version.text().equals(m.version())) {
      String given = Manifest.isSemver(version.text())
          ? "its package manager " + Quoting.forMessage(version.text())
          : "and the version its package manager gives isn't a semantic version";
      throw HausException.of(ErrorCode.PACKAGE_VERSION, "the package.haus of " + m.name() + " says version "
          + Quoting.forMessage(m.version()) + ", " + given + " (" + SchemaFiles.shown(shown) + ")");
    }
  }

  // ── the official packages ──

  /** The official packages, built in: their files are those of extensions/ at the version shipped. */
  private static final class Official {
    static final Map<String, HausPackage> BY_NAME = load();

    private static Map<String, HausPackage> load() {
      Map<String, HausPackage> out = new LinkedHashMap<>();
      for (String name : List.of("money", "geo", "net")) {
        byte[] manifest = resource(name, SchemaFiles.MANIFEST_FILE);
        byte[] schema = resource(name, SchemaFiles.SCHEMA_FILE);
        SchemaFiles.FoundPackage found = SchemaFiles.manifestOf(manifest, "@haus-fmt/" + name);
        String key = "official:" + found.manifest.name() + "/" + SchemaFiles.SCHEMA_FILE;
        out.put(found.manifest.name(), new HausPackage(found, SchemaFiles.opened(schema, SchemaFiles.MAX_FILE), key,
            "this library", false, null, List.of(), true, 0));
      }
      return Collections.unmodifiableMap(out);
    }

    private static byte[] resource(String name, String file) {
      String path = "official/" + name + "/" + file;
      try (InputStream in = HausPackage.class.getResourceAsStream(path)) {
        if (in == null) {
          throw new IllegalStateException("the official package " + name + " is missing from this library: " + path);
        }
        return in.readAllBytes();
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
    }
  }

  /**
   * The official package {@code name} ({@code @haus-fmt/money}), built in with its rules, which
   * are in its schema. Every compile has the official packages without it.
   */
  public static Optional<HausPackage> official(String name) {
    return Optional.ofNullable(Official.BY_NAME.get(name));
  }

  /** The official packages, built in: {@code @haus-fmt/money}, {@code @haus-fmt/geo} and {@code @haus-fmt/net}. */
  public static List<HausPackage> official() {
    return List.copyOf(Official.BY_NAME.values());
  }

  // ── bundles ──

  /**
   * The package as a library's bundle (spec/packages.md §3): with the packages its schema imports,
   * which a compile given the bundle is given too. A bundle never carries an official package.
   */
  public HausPackage withDependencies(HausPackage... packages) {
    List<HausPackage> deps = new ArrayList<>(dependencies);
    deps.addAll(Arrays.asList(packages));
    return new HausPackage(found, schema, key, label, inFolder, skipped, List.copyOf(deps), official, bytes);
  }

  private HausPackage withLabel(String value) {
    return new HausPackage(found, schema, key, value, inFolder, skipped, dependencies, official, bytes);
  }

  // ── what it is ──

  /** The package's name, {@code @haus-fmt/money}; empty for a folder's subdirectory that is no package. */
  public String name() {
    return found == null ? "" : found.manifest.name();
  }

  /** The version of its manifest: {@code 1.0.2}. */
  public String version() {
    return found == null ? "" : found.manifest.version();
  }

  /** Its manifest; null for a folder's subdirectory that is no package. */
  public Manifest manifest() {
    return found == null ? null : found.manifest;
  }

  /** Its directory (a real path) for a package read from one; empty for plain data and the official ones. */
  public Optional<Path> dir() {
    return found == null || found.dir == null || label != null ? Optional.empty() : Optional.of(Path.of(found.dir));
  }

  /** Whether it is one of the official packages built into this library. */
  public boolean isOfficial() {
    return official;
  }

  /**
   * Why a subdirectory of a folder that {@link #readFolder} read is no package (its manifest can't
   * be read, or its package.json gives another version); empty for a package.
   */
  public Optional<HausException> skipped() {
    return Optional.ofNullable(skipped);
  }

  /** Whether its manifest and schema texts are byte for byte the other's. */
  boolean sameTexts(HausPackage other) {
    return found.manifestText.equals(other.found.manifestText) && schema.state() == SchemaFiles.State.OPENED
        && other.schema.state() == SchemaFiles.State.OPENED && Arrays.equals(schema.bytes(), other.schema.bytes());
  }

  /** The package whose schema.haus is the file a build starts from, read with it: its files are the sources'. */
  static HausPackage entry(SchemaFiles.FoundPackage found, String path, String schemaText) {
    return of(found, SchemaFiles.opened(schemaText.getBytes(StandardCharsets.UTF_8), Integer.MAX_VALUE), path, null,
        false, 0);
  }

  @Override
  public String toString() {
    return skipped != null ? "HausPackage(skipped " + label + ")" : "HausPackage(" + name() + "@" + version() + ")";
  }
}
