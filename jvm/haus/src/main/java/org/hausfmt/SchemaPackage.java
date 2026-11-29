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
import java.util.Set;
import java.util.concurrent.atomic.AtomicLong;

/**
 * A schema package as a value (spec/packages.md §3): its manifest and its schema text, and what
 * the program says about it: the rules it supplies ({@link #withRule}), whether it takes the
 * package shape-only ({@link #shapeOnly}), and, for a library's bundle, the packages its schema
 * imports ({@link #withDependencies}). A package is given to a schema with {@link
 * Sources#withPackage}; a compile looks for no package anywhere else.
 *
 * <p>Packages come from:
 *
 * <ul>
 *   <li>plain data the program has from anywhere: {@link #of(String, String)};
 *   <li>a directory, a folder of them, or classpath resources (a package inside a library's jar):
 *       {@link #read(Path)}, {@link #readFolder(Path)}, {@link #readResources}. Reading is the only
 *       step that touches files; compiling reads none;
 *   <li>the official packages ({@code @haus-fmt/money}, {@code geo}, {@code uuid}), built into this
 *       library with their rules: every schema can import them, and nothing gives them. One with an
 *       official package's name given to a compile must be byte for byte the built-in one ({@code
 *       duplicate-package}). {@link #official(String)} gives one, to take it shape-only.
 * </ul>
 *
 * <p>Immutable and safe for concurrent use: the {@code with…} methods return new values.
 *
 * <pre>{@code
 * SchemaPackage acme = SchemaPackage.read(Path.of("vendor/acme"))
 *     .withRule("Id", v -> v instanceof Value.Text t && t.value().length() == 26
 *         ? Optional.empty() : Optional.of("an id is 26 characters"));
 * Schema schema = Schema.compile(Sources.read(Path.of("order.schema.haus")).withPackage(acme));
 * }</pre>
 */
public final class SchemaPackage {
  private static final AtomicLong KEYS = new AtomicLong();

  final SchemaFiles.FoundPackage found;
  /** Its schema.haus, opened: an error is reported when the package is imported. */
  final SchemaFiles.Opened schema;
  /** The path of its schema.haus among the files of a compile: one per package value. */
  final String key;
  /** How messages name it: its directory, relative to a compile's root, or a label. */
  final String label;
  /** Which rule documents it has; null for plain data, which isn't checked for them. */
  final Set<String> documents;
  final boolean inFolder;
  /** For a folder's subdirectory that is no package: why. */
  final HausException skipped;
  final Map<String, Rule> rules;
  final boolean supplied;
  final boolean shapeOnly;
  final List<SchemaPackage> dependencies;
  final boolean official;

  private SchemaPackage(SchemaFiles.FoundPackage found, SchemaFiles.Opened schema, String key, String label,
      Set<String> documents, boolean inFolder, HausException skipped, Map<String, Rule> rules, boolean supplied,
      boolean shapeOnly, List<SchemaPackage> dependencies, boolean official) {
    this.found = found;
    this.schema = schema;
    this.key = key;
    this.label = label;
    this.documents = documents;
    this.inFolder = inFolder;
    this.skipped = skipped;
    this.rules = rules;
    this.supplied = supplied;
    this.shapeOnly = shapeOnly;
    this.dependencies = dependencies;
    this.official = official;
  }

  private static SchemaPackage of(SchemaFiles.FoundPackage found, SchemaFiles.Opened schema, String key, String label,
      Set<String> documents, boolean inFolder) {
    return new SchemaPackage(found, schema, key, label, documents, inFolder, null, Map.of(), false, false, List.of(),
        false);
  }

  // ── making and reading packages ──

  /**
   * A package of plain data (spec/packages.md §3): the text of its manifest, {@code package.haus},
   * and of its schema, {@code schema.haus}, from wherever the program has them. The manifest is
   * checked now as one read from a directory is (one record with a name and a version, at most 64
   * KiB; its {@code rules} field when a compile reaches the package), and the schema's size.
   *
   * @throws HausException {@code package-manifest} for an invalid manifest, {@code file-too-large}
   *     for a schema over 1 MiB
   */
  public static SchemaPackage of(String manifest, String schema) {
    return of(Source.utf8(Objects.requireNonNull(manifest, "manifest")), Source.utf8(Objects.requireNonNull(schema, "schema")));
  }

  /** {@link #of(String, String)} of UTF-8 bytes. */
  public static SchemaPackage of(byte[] manifest, byte[] schema) {
    SchemaFiles.FoundPackage found = SchemaFiles.manifestOf(manifest.clone(), "a package value");
    if (schema.length > SchemaFiles.MAX_FILE) {
      throw HausException.of(ErrorCode.FILE_TOO_LARGE, "the schema of " + found.manifest.name() + " has "
          + schema.length + " bytes, more than 1 MiB");
    }
    String key = "package-value-" + KEYS.incrementAndGet() + ":" + found.manifest.name() + "/" + SchemaFiles.SCHEMA_FILE;
    return of(found, SchemaFiles.opened(schema.clone(), SchemaFiles.MAX_FILE), key,
        "a package value of " + found.manifest.name(), null, false);
  }

  /**
   * Reads the package in {@code dir} (spec/packages.md §2): its {@code package.haus} and {@code
   * schema.haus}, regular files and not symbolic links ({@code dir} may be one), within their
   * limits and spelled exactly; the version of a {@code package.json} beside the manifest, which
   * must be the manifest's ({@code package-version}); and which rule documents its manifest names
   * it has. A directory without a manifest is {@code import-not-found}. An error in its schema
   * file is reported when a schema imports it.
   *
   * @throws HausException if the package can't be read
   */
  public static SchemaPackage read(Path dir) {
    String resolved;
    try {
      resolved = SchemaFiles.realPath(dir.toString());
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, SchemaFiles.shown(dir.toString()) + ": " + SchemaFiles.describe(e));
    }
    SchemaFiles.PackageFiles files = SchemaFiles.readPackage(resolved, dir.toString());
    checkVersion(files.pkg(), SchemaFiles.lenientVersion(resolved), dir.toString());
    return of(files.pkg(), files.schema(), Paths.get(resolved, SchemaFiles.SCHEMA_FILE).toString(), null, files.documents(),
        false);
  }

  /**
   * Reads the package whose files are the classpath resources {@code prefix/package.haus}, {@code
   * prefix/schema.haus} and, if there, {@code prefix/package.json} and {@code prefix/rules/…} of
   * {@code loader} (spec/packages.md §2, a file tree given by code), such as a schema package
   * published inside a library's jar, under the requirements of a directory. A resource that is a
   * file on disk (a class loader over a directory) is read as that directory; a jar holds no links.
   *
   * @param prefix the resources' directory, {@code /}-separated ({@code schemas/orders}); empty
   *     for the class loader's root
   * @throws HausException if the package can't be read: no {@code package.haus} is {@code
   *     import-not-found}
   */
  public static SchemaPackage readResources(ClassLoader loader, String prefix) {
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
      SchemaPackage pkg = read(manifest != null ? path.getParent() : path);
      return pkg.withLabel(res.label());
    }
    if (manifest == null) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND,
          SchemaFiles.shown(res.label()) + " is not a schema package: it has no " + SchemaFiles.MANIFEST_FILE);
    }
    SchemaFiles.PackageFiles files = SchemaFiles.readPackage(res);
    checkVersion(files.pkg(), SchemaFiles.lenientVersion(res), res.label());
    return of(files.pkg(), files.schema(), files.pkg().dir + SchemaFiles.SCHEMA_FILE, res.label(), files.documents(), false);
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
   *     too-many-files} if it has more than 4096 entries
   */
  public static List<SchemaPackage> readFolder(Path folder) {
    String shownFolder = SchemaFiles.shown(folder.toString());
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
        if (SchemaFiles.listed(entry.resolve(SchemaFiles.MANIFEST_FILE).toString())) {
          dirs.add(entry.toString());
        }
      }
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shownFolder + ": " + SchemaFiles.describe(e));
    } catch (DirectoryIteratorException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shownFolder + ": " + SchemaFiles.describe(e.getCause()));
    }
    Collections.sort(dirs);
    List<SchemaPackage> out = new ArrayList<>();
    for (String dir : dirs) {
      Path entryName = Path.of(dir).getFileName();
      String named = realName == null ? entryName.toString() : realName.resolve(entryName).toString();
      try {
        String resolved = SchemaFiles.realPath(dir);
        SchemaFiles.PackageFiles files = SchemaFiles.readPackage(resolved, named);
        checkVersion(files.pkg(), SchemaFiles.lenientVersion(resolved), named);
        out.add(of(files.pkg(), files.schema(), Paths.get(resolved, SchemaFiles.SCHEMA_FILE).toString(), null,
            files.documents(), true));
      } catch (IOException e) {
        out.add(skippedDir(named, HausException.of(ErrorCode.IMPORT_NOT_FOUND, SchemaFiles.describe(e))));
      } catch (HausException e) {
        out.add(skippedDir(named, e));
      }
    }
    return List.copyOf(out);
  }

  private static SchemaPackage skippedDir(String named, HausException why) {
    return new SchemaPackage(null, null, null, named, null, true, why, Map.of(), false, false, List.of(), false);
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
    static final Map<String, SchemaPackage> BY_NAME = load();

    private static Map<String, SchemaPackage> load() {
      Map<String, SchemaPackage> out = new LinkedHashMap<>();
      for (String name : List.of("money", "geo", "uuid")) {
        byte[] manifest = resource(name, SchemaFiles.MANIFEST_FILE);
        byte[] schema = resource(name, SchemaFiles.SCHEMA_FILE);
        SchemaFiles.FoundPackage found = SchemaFiles.manifestOf(manifest, "@haus-fmt/" + name);
        String key = "official:" + found.manifest.name() + "/" + SchemaFiles.SCHEMA_FILE;
        out.put(found.manifest.name(), new SchemaPackage(found, SchemaFiles.opened(schema, SchemaFiles.MAX_FILE), key,
            "this library", null, false, null, OfficialRules.of(found.manifest.name()), false, false, List.of(), true));
      }
      return Collections.unmodifiableMap(out);
    }

    private static byte[] resource(String name, String file) {
      String path = "official/" + name + "/" + file;
      try (InputStream in = SchemaPackage.class.getResourceAsStream(path)) {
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
   * The official package {@code name} ({@code @haus-fmt/money}), built in with its rules: to take
   * it shape-only, {@code SchemaPackage.official("@haus-fmt/money").orElseThrow().shapeOnly()}.
   * Every compile has the official packages without it.
   */
  public static Optional<SchemaPackage> official(String name) {
    return Optional.ofNullable(Official.BY_NAME.get(name));
  }

  /** The official packages, built in: {@code @haus-fmt/money}, {@code @haus-fmt/geo}, {@code @haus-fmt/uuid}. */
  public static List<SchemaPackage> official() {
    return List.copyOf(Official.BY_NAME.values());
  }

  // ── what the program says about a package ──

  /**
   * The package taken shape-only (spec/packages.md §7): its types' rules are not checked, their
   * values are checked for their shape only, and {@code missing-rule} is not reported for them.
   * It applies to the official packages too. It doesn't excuse a broken {@code rules} field.
   */
  public SchemaPackage shapeOnly() {
    return new SchemaPackage(found, schema, key, label, documents, inFolder, skipped, rules, supplied, true, dependencies,
        official);
  }

  /**
   * The package with the program's implementation of the rule its manifest gives the type {@code
   * typeName} (spec/packages.md §7, "Supplying a package's rule"). A rule for a type the
   * manifest's {@code rules} field gives none, or for an official package, whose rules are built
   * in, is a mistake of the program's configuration, which {@link Schema#compile} reports with an
   * {@link IllegalArgumentException}.
   */
  public SchemaPackage withRule(String typeName, Rule rule) {
    Map<String, Rule> more = new HashMap<>(rules);
    more.put(Objects.requireNonNull(typeName, "typeName"), Objects.requireNonNull(rule, "rule"));
    return new SchemaPackage(found, schema, key, label, documents, inFolder, skipped, Map.copyOf(more), true, shapeOnly,
        dependencies, official);
  }

  /**
   * The package as a library's bundle (spec/packages.md §3): with the packages its schema imports,
   * which a compile given the bundle is given too. A bundle never carries an official package.
   */
  public SchemaPackage withDependencies(SchemaPackage... packages) {
    List<SchemaPackage> deps = new ArrayList<>(dependencies);
    deps.addAll(Arrays.asList(packages));
    return new SchemaPackage(found, schema, key, label, documents, inFolder, skipped, rules, supplied, shapeOnly,
        List.copyOf(deps), official);
  }

  private SchemaPackage withLabel(String value) {
    return new SchemaPackage(found, schema, key, value, documents, inFolder, skipped, rules, supplied, shapeOnly,
        dependencies, official);
  }

  // ── what it is ──

  /** The package's name, {@code @haus-fmt/money}; empty for a folder's subdirectory that is no package. */
  public String name() {
    return found == null ? "" : found.manifest.name();
  }

  /** The version of its manifest: {@code 1.0.1}. */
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

  /** Whether the program takes it shape-only. */
  public boolean isShapeOnly() {
    return shapeOnly;
  }

  /**
   * Why a subdirectory of a folder that {@link #readFolder} read is no package (its manifest can't
   * be read, or its package.json gives another version); empty for a package.
   */
  public Optional<HausException> skipped() {
    return Optional.ofNullable(skipped);
  }

  /** Whether its manifest and schema texts are byte for byte the other's. */
  boolean sameTexts(SchemaPackage other) {
    return found.manifestText.equals(other.found.manifestText) && schema.state() == SchemaFiles.State.OPENED
        && other.schema.state() == SchemaFiles.State.OPENED && Arrays.equals(schema.bytes(), other.schema.bytes());
  }

  /** This package and a copy of it given again: shape-only if either is, with the rules of both. */
  SchemaPackage merged(SchemaPackage other) {
    Map<String, Rule> both = new HashMap<>(rules);
    both.putAll(other.rules);
    return new SchemaPackage(found, schema, key, label, documents, inFolder, skipped, Map.copyOf(both),
        supplied || other.supplied, shapeOnly || other.shapeOnly, dependencies, official);
  }

  /** The package whose schema.haus is the file a build starts from, read with it. */
  static SchemaPackage entry(SchemaFiles.FoundPackage found, String path, String schemaText) {
    return of(found, SchemaFiles.opened(schemaText.getBytes(StandardCharsets.UTF_8), Integer.MAX_VALUE), path, null, null,
        false);
  }

  @Override
  public String toString() {
    return skipped != null ? "SchemaPackage(skipped " + label + ")" : "SchemaPackage(" + name() + "@" + version() + ")";
  }
}
