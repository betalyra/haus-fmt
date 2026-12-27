package org.hausfmt;

import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.net.JarURLConnection;
import java.net.MalformedURLException;
import java.net.URISyntaxException;
import java.net.URL;
import java.net.URLConnection;
import java.nio.channels.Channels;
import java.nio.channels.SeekableByteChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.AccessDeniedException;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.DirectoryStream;
import java.nio.file.FileSystemException;
import java.nio.file.FileSystemLoopException;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.NotDirectoryException;
import java.nio.file.OpenOption;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.SecureDirectoryStream;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.BasicFileAttributeView;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Supplier;
import java.util.jar.JarEntry;

/**
 * Reading the files a schema imports (spec §13.3), and the files of packages (spec/packages.md §2): reading is the one step that touches
 * files, and a compile replays what it found ({@link Sources}) and reads nothing.
 * Resolution happens when a schema is loaded, never while data is parsed, and never over the
 * network (§9).
 *
 * <p>Every file is read the same way ("Files read", §13.3): the entry file by its real path, the
 * files of relative imports by the path their names walk down to (which has no links), a package's {@code package.haus}, {@code schema.haus} and
 * {@code package.json} by name in the package's real directory, each without following a link at
 * its last name ({@link LinkOption#NOFOLLOW_LINKS}, O_NOFOLLOW on Unix). Java can't open a file
 * without blocking or ask an open channel for its type, so the type is checked just before the
 * open, without following links, and a regular file is opened; after the open the file at the
 * path must still be a regular file with the same {@link BasicFileAttributes#fileKey() key}
 * (device and inode on Unix), where the platform gives one. The size is checked on the opened
 * channel, and the file is read from it, at most one byte past the limit. <b>The race that is
 * left</b>: a regular file swapped for a FIFO between the check and the open blocks the open,
 * and so the build, until something writes to the FIFO. Only someone who may write to the
 * schema's directories can do that. Java can't ask an open channel for its key either, so the
 * key compared after the open is the one at the path (in the directory's handle); on Windows the
 * platform gives no key at all ({@code fileKey()} is null), and only the type is checked.
 *
 * <p>The walk down a relative import's names is made on handles (spec §13.3,
 * packages.files.walk-by-handle) where the platform gives a {@link SecureDirectoryStream} (Linux,
 * macOS on a recent JDK): each directory is opened in the one before it without following a link,
 * listed through its handle for the spelling, and the file is opened in the last one, so a directory
 * swapped for a link after it was looked at is never followed. Where there is none (Windows, macOS
 * on JDK 17), each name is checked by its path without following links and the file opened by its
 * path; after it is read, its path must still be its real path, or the text is not used. So only a
 * directory swapped for a link and back again while the file is opened would be followed (the file
 * opened is still checked to be a regular file).
 *
 * <p>The names a build looks up itself ({@code package.haus}, {@code schema.haus}, {@code
 * package.json}) and each name of a relative import match only an entry their directory lists
 * with that spelling, also on file systems that ignore case; a directory that can't be listed
 * finds no name.
 *
 * <p>A build has a root (§13.3, "The root"): the directory of the entry file's real path, or the
 * root given to {@link Sources#read(java.nio.file.Path, java.nio.file.Path)}; both are resolved to real paths once, at the start. A
 * relative import follows no link: each of its names is listed by its directory and is no
 * symbolic link (else {@code import-not-found}), so a relative import stays inside the root when
 * its {@code ..} names do; one whose {@code ..} names go above it is {@code import-outside-root}
 * before anything is looked at. Messages show paths relative to the root ({@code ../vendor/x} for
 * a package outside it).
 *
 * <p>An instance is the files one schema reads, each once, by real path, so that every import of a
 * file sees the same text: the entry file, its package's manifest if it is a package's schema, and
 * at most {@link #MAX_FILES} schema files with the entry file, whose limit is checked before one is
 * opened. Each directory is listed once too: every name looked up in it is checked against the
 * same list. What it reads and lists together has limits too, {@link #MAX_TEXTS} and {@link
 * #MAX_ENTRIES}, checked before a file is read and at each entry. A package, or a folder of them, is
 * read with an instance of its own; a compile checks the texts of all that it is given together.
 *
 * <p>Paths are strings: real paths (absolute, every link resolved) where the comments say so. A
 * package given as classpath resources that aren't files on disk (in a jar) has the URL of its
 * directory as its path, and is shown as {@code classpath:prefix}.
 */
final class SchemaFiles {
  /** A schema package's manifest: {@code { name, version }}. */
  static final String MANIFEST_FILE = "package.haus";
  /** A schema package's one schema file, next to its manifest. */
  static final String SCHEMA_FILE = "schema.haus";
  /** The npm wrapper of a package, whose version the manifest's must equal. */
  static final String PACKAGE_JSON = "package.json";
  /** The extension of schema files, always added to relative imports: ./common is common.schema.haus. */
  static final String EXTENSION = ".schema.haus";

  /** The largest package.haus, in bytes (64 KiB). */
  static final int MAX_MANIFEST = 64 << 10;
  /** The largest schema file and package.json, in bytes (1 MiB). */
  static final int MAX_FILE = 1 << 20;
  /** The most entries a folder of packages may have. */
  static final int MAX_FOLDER_ENTRIES = 4096;
  /**
   * The most schema files one schema reads, the root included (manifests and package.json don't
   * count). The resolver counts them: files read once, and copies of packages whose imports are
   * resolved again.
   */
  static final int MAX_FILES = 256;
  /**
   * The most bytes the texts of one build have together (16 MiB): its schema files, manifests and
   * package.json files, read or given as values.
   */
  static final int MAX_TEXTS = 16 << 20;
  /** The most entries of the directories that one build lists to look names up in, together. */
  static final int MAX_ENTRIES = 1 << 20;

  private static final LinkOption[] NOFOLLOW = {LinkOption.NOFOLLOW_LINKS};
  private static final Set<OpenOption> READ_NOFOLLOW = Set.of(StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS);

  /** Which file is read, and so its limit. */
  enum Kind {
    /** A package's package.haus: at most 64 KiB. */
    MANIFEST(MAX_MANIFEST),
    /** A package's schema.haus. */
    PACKAGE_SCHEMA(MAX_FILE),
    /** A package's package.json. */
    PACKAGE_JSON(MAX_FILE),
    /** A schema file outside packages, read at its real path. */
    SCHEMA(MAX_FILE);

    final int limit;

    Kind(int limit) {
      this.limit = limit;
    }
  }

  /** What opening a file gave. */
  enum State {
    OPENED,
    MISSING,
    /** A symbolic link, a directory, a FIFO, …: not read. */
    NOT_REGULAR,
    TOO_LARGE,
    FAILED
  }

  /** A file opened: its bytes, its size if too large, or why it failed. */
  record Opened(State state, byte[] bytes, long size, String why) {
    static final Opened MISSING = new Opened(State.MISSING, null, 0, null);
    static final Opened NOT_REGULAR = new Opened(State.NOT_REGULAR, null, 0, null);

    static Opened tooLarge(long size) {
      return new Opened(State.TOO_LARGE, null, size, null);
    }

    static Opened failed(String why) {
      return new Opened(State.FAILED, null, 0, why);
    }

    static Opened read(byte[] bytes, int limit) {
      return bytes.length > limit ? tooLarge(bytes.length) : new Opened(State.OPENED, bytes, bytes.length, null);
    }
  }

  /**
   * A package given as classpath resources (spec §13.3, a read-only file tree given by code):
   * its files are the resources {@code prefix/package.haus}, {@code prefix/schema.haus} and
   * {@code prefix/package.json} of the class loader. Used for resources that aren't files on disk
   * (in a jar); a resource that is a file is read as the directory it is in.
   */
  record Resources(ClassLoader loader, String prefix) {
    Resources {
      Objects.requireNonNull(loader, "loader");
      Objects.requireNonNull(prefix, "prefix");
    }

    /** The resource name of a file of the package. */
    String name(String file) {
      return prefix.isEmpty() ? file : prefix + "/" + file;
    }

    URL url(String file) {
      return loader.getResource(name(file));
    }

    /** How messages name the package. */
    String label() {
      return "classpath:" + prefix;
    }

    /** The package's path: the URL of its directory, from its manifest's. */
    static String dirOf(URL manifest) {
      String u = manifest.toString();
      return u.substring(0, u.length() - MANIFEST_FILE.length());
    }
  }

  /** A schema file an import names, read. */
  static final class Source {
    /** Its real path: two imports reach the same file when it is the same. */
    final String path;
    final String text;
    /** The package, for a package's schema.haus; null otherwise. */
    final FoundPackage pkg;

    Source(String path, String text, FoundPackage pkg) {
      this.path = path;
      this.text = text;
      this.pkg = pkg;
    }
  }

  /** A package, with its manifest checked. */
  static final class FoundPackage {
    final Manifest manifest;
    /** Its real path (for classpath resources in a jar, the URL of its directory). */
    final String dir;
    /** The text of its package.haus: copies of a package have the same. */
    final String manifestText;

    FoundPackage(Manifest manifest, String dir, String manifestText) {
      this.manifest = manifest;
      this.dir = dir;
      this.manifestText = manifestText;
    }
  }

  /** The version a package.json gives, if {@code present}. */
  record Version(String text, boolean present) {
    static final Version NONE = new Version(null, false);
  }

  /** The schema files outside packages opened, by real path: a {@link Source}, or the {@link HausException} opening it gave. */
  private final Map<String, Object> schemas = new HashMap<>();
  /** The names each directory lists, by its path; empty for one that can't be listed. */
  private final Map<Path, Optional<Set<String>>> listings = new HashMap<>();
  /** The bytes of the files read, and the entries of the directories listed. */
  private long texts;
  int entries;
  /** The packages whose schema.haus has been read, by its path: they import no files. */
  private final Map<String, FoundPackage> packageSchemas = new HashMap<>();
  /** How messages name the paths of packages of classpath resources in a jar, and of package values. */
  private final Map<String, String> labels = new HashMap<>();
  /** The root (a real path); null until the entry file is read, and for a schema given as text. */
  private String root;
  /** The entry file as messages show it. */
  private String entry;
  /**
   * What reading the sources found, which a compile replays without reading ({@link Sources}):
   * the result of each relative import, by {@link #relKey}, a {@link Source} or a {@link
   * HausException}; and the entry's package, if it is a package's schema.haus. Null while reading.
   */
  private Map<String, Object> replay;

  private Object entryPackage;
  /** The schema files of plain data, by their paths relative to the root; null for files on disk. */
  private Map<String, String> virtual;

  /** A cache for reading one schema's sources: each file is read at most once, by its real path. */
  SchemaFiles() {}

  /**
   * The files of a compile, which reads none: it replays what reading the sources found ({@code
   * relative}, {@code entryPackage}), or resolves relative imports among {@code virtual} files.
   */
  static SchemaFiles replaying(String root, String entry, Map<String, Object> relative, Object entryPackage,
      Map<String, String> virtual) {
    SchemaFiles f = new SchemaFiles();
    f.root = root;
    f.entry = entry;
    f.replay = relative;
    f.entryPackage = entryPackage;
    f.virtual = virtual;
    return f;
  }

  /** Beside the keys of relative imports, that of the limit at which reading them stopped, if it did. */
  static final String STOPPED = "";

  /** The key of the relative import {@code module} of the file at {@code from}. */
  static String relKey(String from, String module) {
    return from + "\u0000" + module;
  }

  /** The root, a real path; null for sources of text. */
  String root() {
    return root;
  }

  /** The entry file as messages show it; null for sources of text. */
  String entry() {
    return entry;
  }

  /** Names {@code path} (a package's directory or schema) {@code label} in messages. */
  void label(String path, String label) {
    labels.put(path, label);
  }

  /** Notes that the schema.haus at {@code path} is the package's: it imports no files. */
  void notePackage(String path, FoundPackage pkg) {
    packageSchemas.put(path, pkg);
  }

  // ── reading files ──

  /** The bytes of the files read so far. */
  long texts() {
    return texts;
  }

  /** {@code too-many-files} if the texts of a build have more than {@link #MAX_TEXTS} bytes together. */
  static void checkTexts(long bytes) {
    if (bytes > MAX_TEXTS) {
      throw HausException.of(ErrorCode.TOO_MANY_FILES,
          "the files of the build have more than " + MAX_TEXTS + " bytes together");
    }
  }

  /** Reads a file opened, of {@code size} bytes as it says: at most {@code limit}, and what the build may still read. */
  private Opened read(InputStream in, long size, int limit) throws IOException {
    if (size > limit) {
      return Opened.tooLarge(size);
    }
    checkTexts(texts + Math.max(0, size));
    byte[] bytes = in.readNBytes((int) Math.min(limit, MAX_TEXTS - texts) + 1);
    if (bytes.length > limit) {
      return Opened.tooLarge(bytes.length);
    }
    texts += bytes.length;
    checkTexts(texts);
    return new Opened(State.OPENED, bytes, bytes.length, null);
  }

  /**
   * Reads the file at path, a regular file, not through a link at its last name, of at most
   * {@code limit} bytes, whose size is checked on the opened channel.
   */
  private Opened readFile(String path, int limit) {
    Path p;
    try {
      p = Paths.get(path);
    } catch (InvalidPathException e) {
      return Opened.MISSING;
    }
    BasicFileAttributes before;
    try {
      before = Files.readAttributes(p, BasicFileAttributes.class, NOFOLLOW);
    } catch (IOException e) {
      return failedOpen(p, e);
    }
    // Checked before the open, which would block on a FIFO: the race left is in the class comment.
    if (!before.isRegularFile()) {
      return Opened.NOT_REGULAR;
    }
    try (SeekableByteChannel channel = Files.newByteChannel(p, READ_NOFOLLOW)) {
      // Still the file checked, where the platform gives files a key (device and inode).
      Object key = before.fileKey();
      if (key != null) {
        BasicFileAttributes after = Files.readAttributes(p, BasicFileAttributes.class, NOFOLLOW);
        if (!after.isRegularFile() || !key.equals(after.fileKey())) {
          return Opened.NOT_REGULAR;
        }
      }
      return read(Channels.newInputStream(channel), channel.size(), limit);
    } catch (IOException e) {
      // Replaced by a link between the check and the open (O_NOFOLLOW refused it), or removed.
      return failedOpen(p, e);
    }
  }

  /** What a failed open or check means: a missing file, something that isn't a file, or an error. */
  private static Opened failedOpen(Path p, IOException e) {
    BasicFileAttributes at;
    try {
      at = Files.readAttributes(p, BasicFileAttributes.class, NOFOLLOW);
    } catch (IOException lerr) {
      return e instanceof NoSuchFileException ? Opened.MISSING : Opened.failed(describe(e));
    }
    if (!at.isRegularFile()) {
      return Opened.NOT_REGULAR;
    }
    return e instanceof NoSuchFileException ? Opened.MISSING : Opened.failed(describe(e));
  }

  /**
   * Reads a resource that isn't a file on disk (in a jar): at most {@code limit} bytes. A jar
   * holds no links; an entry that is a directory is not a regular file. A file: URL is read as a
   * file, spelled as its directory lists it.
   */
  private Opened readResource(URL url, int limit) {
    if (url == null) {
      return Opened.MISSING;
    }
    if (url.getProtocol().equals("file")) {
      String path;
      try {
        path = Paths.get(url.toURI()).toString();
      } catch (URISyntaxException | IllegalArgumentException e) {
        return Opened.MISSING;
      }
      return listed(path) ? readFile(path, limit) : Opened.MISSING;
    }
    try {
      URLConnection c = url.openConnection();
      c.setUseCaches(false);
      // Opened first, so that closing it closes the jar it opened.
      try (InputStream in = c.getInputStream()) {
        if (c instanceof JarURLConnection j) {
          JarEntry e = j.getJarEntry();
          if (e == null || e.isDirectory()) {
            return Opened.NOT_REGULAR;
          }
        }
        return read(in, c.getContentLengthLong(), limit);
      }
    } catch (FileNotFoundException e) {
      return Opened.MISSING; // no such entry beside the manifest
    } catch (IOException e) {
      return Opened.failed(describe(e));
    }
  }

  /**
   * Reads the file at path as {@code kind} says. A package's file is found only if its directory
   * lists its name with that spelling.
   */
  private Opened open(String path, Kind kind) {
    return kind == Kind.SCHEMA || listed(path) ? readFile(path, kind.limit) : Opened.MISSING;
  }

  /**
   * A file of a package of classpath resources beside its manifest: resolved against the
   * manifest's URL, so that every file of the package comes from where its manifest is (the same
   * jar), never from another entry of the class path with the same resource name.
   */
  static URL sibling(URL manifest, String file) {
    try {
      return new URL(manifest, file);
    } catch (MalformedURLException e) {
      return null;
    }
  }

  /**
   * The version the package.json beside the manifest of a package given explicitly (dir is its
   * real path) gives, if it gives one. Such a package.json only gives a version: one that can't
   * be read (a link, not a regular file, too large, not JSON) is ignored, and is no error (spec
   * §13.3, "Package versions").
   */
  Version lenientVersion(String dir) {
    return versionOf(open(join(dir, PACKAGE_JSON), Kind.PACKAGE_JSON));
  }

  /** {@link #lenientVersion} for a package of classpath resources in a jar: the package.json beside its manifest. */
  Version lenientVersion(Resources res) {
    URL manifest = res.url(MANIFEST_FILE);
    return manifest == null ? Version.NONE : versionOf(readResource(sibling(manifest, PACKAGE_JSON), MAX_FILE));
  }

  private static Version versionOf(Opened r) {
    if (r.state() != State.OPENED) {
      return Version.NONE;
    }
    // The core's JSON import: a package.json that it rejects (not UTF-8, not JSON, a key twice)
    // gives no version.
    Value doc;
    try {
      doc = HausJson.importJson(r.bytes(), Limits.DEFAULT);
    } catch (HausException e) {
      doc = null;
    }
    if (doc instanceof Value.Record rec && rec.get("version") instanceof Value.Text version) {
      return new Version(version.value(), true);
    }
    return Version.NONE;
  }

  /**
   * A package's files, read (spec/packages.md §2): its manifest, checked; and its schema.haus as
   * opened, whose error, if any, is reported when the package is imported.
   */
  record PackageFiles(FoundPackage pkg, Opened schema) {}

  /**
   * Reads the package in dir (a real path); {@code display} names it in messages, as the
   * application gave it. A missing or invalid manifest is an error now.
   */
  PackageFiles readPackage(String dir, String display) {
    FoundPackage pkg = manifestOf(dir, shown(display), open(join(dir, MANIFEST_FILE), Kind.MANIFEST));
    return new PackageFiles(pkg, open(join(dir, SCHEMA_FILE), Kind.PACKAGE_SCHEMA));
  }

  /** Reads a package of classpath resources in a jar, as {@link #readPackage(String, String)} a directory. */
  PackageFiles readPackage(Resources res) {
    URL manifest = res.url(MANIFEST_FILE);
    String dir = Resources.dirOf(manifest);
    FoundPackage pkg = manifestOf(dir, shown(res.label()), readResource(manifest, MAX_MANIFEST));
    return new PackageFiles(pkg, readResource(sibling(manifest, SCHEMA_FILE), MAX_FILE));
  }

  /** A package's text of plain data, opened as a file of {@code limit} bytes at most would be. */
  static Opened opened(byte[] bytes, int limit) {
    return Opened.read(bytes, limit);
  }

  /** Checks the manifest of a package, opened; {@code shown} names the package in messages, escaped. */
  private static FoundPackage manifestOf(String dir, String shown, Opened r) {
    String file = shown + "/" + MANIFEST_FILE;
    switch (r.state()) {
      case MISSING:
        throw notFound(shown + " is not a schema package: it has no " + MANIFEST_FILE);
      case NOT_REGULAR:
        throw HausException.of(ErrorCode.PACKAGE_PATH,
            "the manifest " + file + " is a symbolic link or not a regular file; it is not read");
      case TOO_LARGE:
        throw invalidManifest(file, "the manifest has " + r.size() + " bytes, more than 64 KiB");
      case FAILED:
        throw notFound(file + ": " + r.why());
      default:
        break;
    }
    byte[] bytes = r.bytes();
    if (Scan.invalidUtf8(bytes, 0, bytes.length) < bytes.length) {
      throw invalidManifest(file, "the manifest is not UTF-8");
    }
    Manifest m;
    try {
      m = Manifest.parse(bytes);
    } catch (HausException e) {
      throw invalidManifest(file, e.reason());
    }
    return new FoundPackage(m, dir, new String(bytes, StandardCharsets.UTF_8));
  }

  /** package-manifest, in the manifest {@code file} (shown, escaped). */
  private static HausException invalidManifest(String file, String why) {
    return HausException.of(ErrorCode.PACKAGE_MANIFEST, file + ": " + why);
  }

  /** Checks the manifest of a package of plain data; {@code display} names it in messages. */
  static FoundPackage manifestOf(byte[] text, String display) {
    return manifestOf(null, shown(display), Opened.read(text, MAX_MANIFEST));
  }

  /**
   * Reads a schema file: a package's schema.haus, or a file outside packages at its real path.
   * {@code missingWhy} says why a missing one is missing.
   */
  private String schemaText(String path, Kind kind, Supplier<String> missingWhy) {
    return schemaText(open(path, kind), path, kind, missingWhy);
  }

  String schemaText(Opened r, String path, Kind kind, Supplier<String> missingWhy) {
    switch (r.state()) {
      case OPENED:
        return text(r.bytes());
      case MISSING:
        throw notFound(missingWhy.get());
      case NOT_REGULAR:
        if (kind == Kind.PACKAGE_SCHEMA) {
          throw HausException.of(ErrorCode.PACKAGE_PATH, show(path) + " is a symbolic link or not a regular file; it is not read");
        }
        throw notFound(show(path) + " is not a regular file; it is not read");
      case TOO_LARGE:
        throw tooLarge(show(path), r.size());
      default:
        throw notFound(show(path) + ": " + r.why());
    }
  }

  /**
   * The text of a schema file. Invalid UTF-8 is {@code invalid-utf8} at its line and column in
   * the file, as the schema parser would report it; the reason doesn't name the file.
   */
  private static String text(byte[] bytes) {
    int bad = Scan.invalidUtf8(bytes, 0, bytes.length);
    if (bad < bytes.length) {
      throw new org.hausfmt.Source(bytes).error(new SyntaxError(bad, ErrorCode.INVALID_UTF8, "invalid UTF-8"));
    }
    return new String(bytes, StandardCharsets.UTF_8);
  }

  // ── packages ──

  /**
   * Reads the file module ({@code ./common}, {@code ../shared/money}, a path by grammar {@code
   * path}) imports, next to the file at from (a real path; null for a schema given as text, which
   * imports no files). A package imports no files ({@code package-path}). The other checks come in
   * the order of spec §13.3 ("Resolution"), the first that fails giving the error: the {@code ..}
   * names stay inside the root, checked on the text before anything is looked at ({@code
   * import-outside-root}); the walk down the names, each listed with that spelling and none a
   * symbolic link ({@code import-not-found}); a target outside a package's directory ({@code
   * package-path}); then the file, regular and within its limit. A file that would be one more
   * than {@link #MAX_FILES} is {@code too-many-files} when it would be opened, and isn't.
   */
  Source openRelative(String module, String from) {
    if (from == null) {
      throw HausException.of(ErrorCode.IMPORT_UNAVAILABLE, "a schema read from text imports no files (load it from its file)");
    }
    FoundPackage importer = packageSchemas.get(from);
    if (importer != null) {
      throw HausException.of(ErrorCode.PACKAGE_PATH, "the schema of " + importer.manifest.name()
          + " can't import files, only packages by name");
    }
    if (virtual != null) {
      return virtualRelative(module, from);
    }
    if (replay != null) {
      Object r = replay.get(relKey(from, module));
      if (r instanceof Source s) {
        return s;
      }
      if (r instanceof HausException e) {
        throw e;
      }
      // Reading stopped before it.
      throw (HausException) replay.get(STOPPED);
    }
    // `..` only at the start (grammar `path`), and no link is followed: going up from the real
    // directory of the importing file means the same on the text and on the file system.
    List<String> names = List.of((module + EXTENSION).split("/", -1));
    int ups = (int) names.stream().takeWhile(".."::equals).count();
    Path top = Paths.get(parent(from));
    for (int i = 0; i < ups && top != null; i++) {
      top = top.getParent();
    }
    if (top == null || root != null && !top.startsWith(Paths.get(root))) {
      throw outsideRoot(shown(module) + " goes above the build's root directory; nothing there is looked at");
    }
    int first = (int) names.stream().takeWhile(n -> n.equals(".") || n.equals("..")).count();
    return walkByHandle(top, names.subList(first, names.size()));
  }

  /**
   * The schema file at path, the end of a relative import's walk: checked to be in no package's
   * directory, then opened by {@code read}, once for all its imports.
   */
  private Source schemaAt(String path, Supplier<Opened> read) {
    checkOutsidePackages(path);
    Object r = schemas.get(path);
    if (r == null) {
      if (schemas.size() >= MAX_FILES) {
        throw HausException.of(ErrorCode.TOO_MANY_FILES, "more than " + MAX_FILES + " schema files are imported");
      }
      try {
        r = new Source(path, schemaText(read.get(), path, Kind.SCHEMA, () -> "file not found: " + show(path)), null);
      } catch (HausException e) {
        r = e;
      }
      schemas.put(path, r);
    }
    if (r instanceof HausException e) {
      throw e;
    }
    return (Source) r;
  }

  /**
   * Resolves a relative import among the files of plain data, by the names it spells, from the
   * directory of {@code from}; never above the root ({@code import-outside-root}).
   */
  private Source virtualRelative(String module, String from) {
    List<String> base = new java.util.ArrayList<>(List.of(from.split("/", -1)));
    base.remove(base.size() - 1);
    for (String name : (module + EXTENSION).split("/", -1)) {
      if (name.equals(".")) {
        continue;
      }
      if (name.equals("..")) {
        if (base.isEmpty()) {
          throw outsideRoot(shown(module) + " goes above the root of the build's files: a relative import stays inside it");
        }
        base.remove(base.size() - 1);
      } else {
        base.add(name);
      }
    }
    String path = String.join("/", base);
    String text = virtual.get(path);
    if (text == null) {
      throw notFound("file not found: " + shown(path));
    }
    return new Source(path, text, null);
  }

  /**
   * The walk down the names of a relative import (spec §13.3, "Resolution") from the real
   * directory dir: each name must be an entry its directory lists with that exact spelling, also
   * on file systems that ignore case or Unicode normalization, and not a symbolic link (seen
   * without following it); each name but the last a directory. A directory that can't be listed
   * can't show how a name is spelled. Nothing behind a link is looked at, and a message about one
   * doesn't say where it points. The path reached has no links; what its last name is (a regular
   * file or not) is checked when it is opened ({@link #schemaAt}), in its directory's handle.
   */
  private Source walkByHandle(Path dir, List<String> names) {
    DirectoryStream<Path> start;
    try {
      start = Files.newDirectoryStream(dir);
    } catch (IOException | InvalidPathException e) {
      return walkByPath(dir, names); // says why
    }
    if (!(start instanceof SecureDirectoryStream<Path> sds)) {
      // No openat on this platform (Windows): names checked by path, the file opened by its path.
      closeQuietly(start);
      return walkByPath(dir, names);
    }
    String target;
    try {
      target = show(dir.resolve(String.join("/", names)).toString());
    } catch (InvalidPathException e) {
      closeQuietly(sds);
      throw notFound("file not found: " + shown(String.join("/", names)));
    }
    SecureDirectoryStream<Path> cur = sds;
    Path at = dir;
    try {
      for (int i = 0; i < names.size(); i++) {
        String name = names.get(i);
        Path rel = at.getFileSystem().getPath(name);
        Path p = at.resolve(name);
        // Listed through the handle: the directory opened, not one put at its path since.
        SecureDirectoryStream<Path> here = cur;
        checkListed(listings.computeIfAbsent(at, d -> namesIn(here)), at, name, target);
        BasicFileAttributes a = attributesIn(cur, rel, target, p);
        if (isLink(a)) {
          throw notFound(show(p.toString())
              + " is a symbolic link: a relative import follows no link, and nothing behind it is read");
        }
        if (i == names.size() - 1) {
          return schemaAt(p.toString(), () -> readIn(here, rel, a));
        }
        if (!a.isDirectory()) {
          throw notFound("file not found: " + target + " (" + show(p.toString()) + " is not a directory)");
        }
        SecureDirectoryStream<Path> next;
        try {
          next = cur.newDirectoryStream(rel, LinkOption.NOFOLLOW_LINKS);
        } catch (IOException e) {
          // Swapped for a link (or removed) since its attributes were read: O_NOFOLLOW refused it.
          throw notFound(show(p.toString())
              + " is a symbolic link or not a directory: a relative import follows no link, and nothing behind it is read");
        }
        closeQuietly(cur);
        cur = next;
        at = p;
      }
      throw new IllegalStateException("a relative import names a file");
    } finally {
      closeQuietly(cur);
    }
  }

  /** The attributes of {@code rel} in the directory {@code dir}'s handle, without following a link. */
  private BasicFileAttributes attributesIn(SecureDirectoryStream<Path> dir, Path rel, String target, Path p) {
    try {
      return dir.getFileAttributeView(rel, BasicFileAttributeView.class, LinkOption.NOFOLLOW_LINKS).readAttributes();
    } catch (IOException e) {
      throw notFound("file not found: " + target + " (" + show(p.toString()) + ": " + describe(e) + ")");
    }
  }

  /**
   * Reads the file {@code rel} in the directory {@code dir}'s handle, as {@link #readFile} reads one
   * by its path: a regular file (checked just before the open, see the class comment), not
   * through a link at its last name, within the limits of a schema file.
   */
  private Opened readIn(SecureDirectoryStream<Path> dir, Path rel, BasicFileAttributes before) {
    if (!before.isRegularFile()) {
      return Opened.NOT_REGULAR;
    }
    try (SeekableByteChannel channel = dir.newByteChannel(rel, READ_NOFOLLOW)) {
      Object key = before.fileKey();
      if (key != null) {
        BasicFileAttributes after =
            dir.getFileAttributeView(rel, BasicFileAttributeView.class, LinkOption.NOFOLLOW_LINKS).readAttributes();
        if (!after.isRegularFile() || !key.equals(after.fileKey())) {
          return Opened.NOT_REGULAR;
        }
      }
      return read(Channels.newInputStream(channel), channel.size(), Kind.SCHEMA.limit);
    } catch (FileSystemLoopException e) {
      return Opened.NOT_REGULAR; // a link put there since: O_NOFOLLOW refused it
    } catch (NoSuchFileException e) {
      return Opened.MISSING;
    } catch (IOException e) {
      return Opened.failed(describe(e));
    }
  }

  private static void closeQuietly(DirectoryStream<Path> s) {
    try {
      s.close();
    } catch (IOException e) {
      // nothing was written
    }
  }

  /** {@link #walkByHandle} where a directory can't be opened as a handle: each name checked, and the file opened, by its path. */
  private Source walkByPath(Path dir, List<String> names) {
    // The file the import names, for messages.
    String target;
    try {
      target = show(dir.resolve(String.join("/", names)).toString());
    } catch (InvalidPathException e) {
      throw notFound("file not found: " + shown(String.join("/", names)));
    }
    Path at = dir;
    for (int i = 0; i < names.size(); i++) {
      String name = names.get(i);
      Path p = at.resolve(name);
      checkListed(listing(at), at, name, target);
      BasicFileAttributes a;
      try {
        a = Files.readAttributes(p, BasicFileAttributes.class, NOFOLLOW);
      } catch (IOException e) {
        throw notFound("file not found: " + target + " (" + show(p.toString()) + ": " + describe(e) + ")");
      }
      if (isLink(a)) {
        throw notFound(show(p.toString())
            + " is a symbolic link: a relative import follows no link, and nothing behind it is read");
      }
      if (!a.isDirectory() && i < names.size() - 1) {
        throw notFound("file not found: " + target + " (" + show(p.toString()) + " is not a directory)");
      }
      at = p;
    }
    Path file = at;
    return schemaAt(file.toString(), () -> {
      Opened read = readFile(file.toString(), Kind.SCHEMA.limit);
      // A directory swapped for a link since it was looked at: what was read isn't given out.
      return isRealPath(file) ? read : Opened.NOT_REGULAR;
    });
  }

  /** Whether {@code p}, names under a real directory, still has no link on it. */
  private static boolean isRealPath(Path p) {
    try {
      return p.toRealPath().equals(p);
    } catch (IOException e) {
      return false;
    }
  }

  /** Checks that the directory dir, which lists {@code names}, has {@code name} spelled so ({@code target} is the import's file). */
  private void checkListed(Optional<Set<String>> names, Path dir, String name, String target) {
    if (names.isEmpty()) {
      throw notFound("file not found: " + target + " (" + show(dir.toString()) + " can't be listed, so how "
          + Quoting.forMessage(name) + " is spelled can't be checked)");
    }
    if (!names.get().contains(name)) {
      throw notFound("file not found: " + target + " (no " + Quoting.forMessage(name)
          + " in its directory: names are spelled as the directory lists them)");
    }
  }

  /**
   * Whether attributes read without following links are a link's: a symbolic link, or on Windows a
   * directory that is a reparse point too (a junction), which Java gives as both a directory and
   * "other".
   */
  private static boolean isLink(BasicFileAttributes a) {
    return a.isSymbolicLink() || a.isDirectory() && a.isOther();
  }

  /** The names dir lists, as it spells them, also on file systems that ignore case; empty if it can't be listed. */
  private Optional<Set<String>> listing(Path dir) {
    return listings.computeIfAbsent(dir, d -> {
      try (DirectoryStream<Path> entries = Files.newDirectoryStream(d)) {
        return namesIn(entries);
      } catch (IOException e) {
        return Optional.empty();
      }
    });
  }

  /** The names an open directory lists; empty if it can't be listed. */
  private Optional<Set<String>> namesIn(DirectoryStream<Path> listing) {
    Set<String> names = new HashSet<>();
    try {
      for (Path e : listing) {
        if (++entries > MAX_ENTRIES) {
          throw HausException.of(ErrorCode.TOO_MANY_FILES,
              "the directories to look names up in have more than " + MAX_ENTRIES + " entries");
        }
        names.add(e.getFileName().toString());
      }
    } catch (DirectoryIteratorException e) {
      return Optional.empty();
    }
    return Optional.of(names);
  }

  /**
   * Checks that the file at path (reached by a relative import, inside the root) is in no
   * package's directory (spec §13.3, "Imports"): the directories from its own up to the root, the
   * root included, each a package's when it lists {@code package.haus} ({@code package-path}). One
   * that can't be listed can't show whether it is a package's: the import fails ({@code
   * import-not-found}), and never passes as one outside a package.
   */
  private void checkOutsidePackages(String path) {
    Path rootPath = Paths.get(root);
    for (Path d = Paths.get(path).getParent(); d != null && d.startsWith(rootPath); d = d.getParent()) {
      Optional<Set<String>> names = listing(d);
      if (names.isEmpty()) {
        throw notFound("whether " + show(d.toString()) + " is a package's directory can't be checked (it can't be listed); "
            + show(path) + " is not read");
      }
      if (names.get().contains(MANIFEST_FILE)) {
        throw HausException.of(ErrorCode.PACKAGE_PATH, "the file is in the package directory " + show(d.toString())
            + ": import the package by its name");
      }
    }
  }

  /**
   * Whether the last name of path is listed by its directory with that spelling, also on file
   * systems that ignore case. A directory that can't be listed lists nothing.
   */
  boolean listed(String path) {
    Path p;
    try {
      p = Paths.get(path);
    } catch (InvalidPathException e) {
      return false;
    }
    Path dir = p.getParent();
    Path name = p.getFileName();
    return dir != null && name != null && exists(path) && listing(dir).orElse(Set.of()).contains(name.toString());
  }

  /**
   * Whether dir is a package's directory: it lists a {@code package.haus}. A directory that has
   * something at that name but can't be listed is taken for one, so that a file in it is never
   * read as a file outside packages.
   */
  private boolean isPackageDir(Path dir) {
    return exists(dir.resolve(MANIFEST_FILE).toString()) && listing(dir).map(names -> names.contains(MANIFEST_FILE)).orElse(true);
  }

  /**
   * Reads the entry file at path: {@code {real path, text}}, with the root the directory of its
   * real path. A package's schema.haus is read as one.
   */
  String[] rootSource(String path) {
    return rootSource(path, null);
  }

  /**
   * Reads the entry file at path: {@code {real path, text}}. The root is {@code rootOption} (a
   * directory that contains the entry file, else {@code import-outside-root}; a relative one is
   * from the directory of the entry file's real path), or by default that directory. The entry
   * file and the root may be reached through links: both are resolved to real paths here, once. A
   * package's schema.haus is read as one.
   */
  String[] rootSource(String path, String rootOption) {
    String resolved;
    try {
      resolved = realPath(path);
    } catch (IOException e) {
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, shown(path) + ": " + describe(e));
    }
    String rootDir = parent(resolved);
    if (rootOption != null) {
      String given;
      try {
        given = realPath(Paths.get(rootDir).resolve(rootOption).toString());
      } catch (IOException e) {
        throw outsideRoot("the root option names no directory that contains the schema file: " + describe(e));
      } catch (InvalidPathException e) {
        throw outsideRoot("the root option names no directory that contains the schema file: it is no path");
      }
      Path entryPath = Paths.get(resolved);
      Path givenPath = Paths.get(given);
      if (!entryPath.startsWith(givenPath) || entryPath.equals(givenPath)) {
        // Shown relative to the root given, as every path of the build.
        String rel;
        try {
          rel = givenPath.relativize(entryPath).toString().replace(java.io.File.separatorChar, '/');
        } catch (IllegalArgumentException e) {
          rel = fileName(resolved);
        }
        throw outsideRoot("the root option doesn't contain the schema file the build starts from (" + shown(rel)
            + " from the root)");
      }
      rootDir = given;
    }
    root = rootDir;
    entry = display(resolved);
    // The names from the root to the entry file are path names, so that its id has the one form of
    // every id (spec §13.3, packages.identity.entry-names): checked before it is read.
    Path fromRoot = Paths.get(rootDir).relativize(Paths.get(resolved));
    for (Path name : fromRoot) {
      if (!SchemaSyntax.isPathName(name.toString())) {
        throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, Quoting.forMessage(name.toString())
            + " on the path of the schema file from the build's root is not a name an import can spell (letters,"
            + " digits, _, - and ., not first): the file has no id, and it is not read");
      }
    }
    Kind kind = isPackageSchema(resolved) ? Kind.PACKAGE_SCHEMA : Kind.SCHEMA;
    try {
      String text = schemaText(resolved, kind, () -> "file not found: " + show(resolved));
      schemas.put(resolved, new Source(resolved, text, null));
      return new String[] {resolved, text};
    } catch (HausException e) {
      throw inFile(e);
    }
  }

  /** Whether the file at path is a package's schema.haus: next to a package.haus. */
  private boolean isPackageSchema(String path) {
    Path p = Paths.get(path);
    return fileName(path).equals(SCHEMA_FILE) && p.getParent() != null && isPackageDir(p.getParent());
  }

  /**
   * The package whose schema.haus is the file at path (a real path), with its manifest checked,
   * or null if the file is no package's schema.haus.
   */
  FoundPackage packageOfFile(String path) {
    FoundPackage pkg;
    if (virtual != null) {
      return null;
    }
    if (replay != null) {
      if (entryPackage instanceof HausException e) {
        throw e;
      }
      pkg = (FoundPackage) entryPackage;
    } else {
      if (!isPackageSchema(path)) {
        return null;
      }
      String dir = parent(path);
      pkg = manifestOf(dir, show(dir), open(join(dir, MANIFEST_FILE), Kind.MANIFEST));
    }
    if (pkg != null) {
      packageSchemas.put(path, pkg);
    }
    return pkg;
  }

  // ── paths ──

  /**
   * A path the application gave (a package's directory, a folder), as messages show it before a
   * schema has a root: an absolute one relative to the working directory ({@code ../vendor/x}),
   * never absolute; a relative one as given. On another drive (Windows), as given.
   */
  static String givenPath(String path) {
    try {
      Path p = Paths.get(path);
      if (!p.isAbsolute()) {
        return path;
      }
      Path cwd = Paths.get("").toAbsolutePath();
      try {
        cwd = cwd.toRealPath();
      } catch (IOException e) {
        // the working directory as it is spelled
      }
      Path from = p.getRoot() != null && p.getRoot().equals(cwd.getRoot()) ? cwd : null;
      if (from == null) {
        return path;
      }
      String rel = from.relativize(p.normalize()).toString().replace(java.io.File.separatorChar, '/');
      return rel.isEmpty() ? "." : rel;
    } catch (IllegalArgumentException e) { // InvalidPathException, another drive
      return path;
    }
  }

  /**
   * The absolute path with every link resolved, of a file that exists. Like Go's filepath.Abs, a
   * {@code ..} is removed before links are resolved.
   *
   * @throws IOException if the file doesn't exist or can't be reached ({@link
   *     NoSuchFileException} for a path that can't name a file)
   */
  static String realPath(String path) throws IOException {
    Path p;
    try {
      p = Paths.get(path);
    } catch (InvalidPathException e) {
      throw new NoSuchFileException(path);
    }
    return p.toAbsolutePath().normalize().toRealPath().toString();
  }

  /** Whether something is at path, without following a link. */
  static boolean exists(String path) {
    try {
      return Files.exists(Paths.get(path), LinkOption.NOFOLLOW_LINKS);
    } catch (InvalidPathException e) {
      return false;
    }
  }

  /**
   * The id of a file outside packages: its path from base, {@code /}-separated, without the
   * extension ({@code billing/common}, {@code ../shared/money}). Different files have different
   * ids.
   */
  static String relativeID(String base, String path) {
    String rel;
    try {
      rel = Paths.get(base).relativize(Paths.get(path)).toString();
    } catch (IllegalArgumentException e) {
      // On another drive (Windows): the path itself.
      rel = path;
    }
    rel = rel.replace(java.io.File.separatorChar, '/');
    return rel.endsWith(EXTENSION) ? rel.substring(0, rel.length() - EXTENSION.length()) : rel;
  }

  /**
   * A file's id: {@code ./} and its path from the root without {@code .schema.haus} (spec §13.3, "Identity",
   * packages.identity.file-prefix), so never a package's ({@code @org/name@N}), a standard
   * module's ({@code std/uuid}) or the prelude's, whatever the file and its project are called:
   * {@code ./std/uuid#Uuid} for {@code std/uuid.schema.haus}, and a codec for
   * {@code std/uuid#Uuid} never runs on it.
   */
  static String fileId(String id) {
    return "./" + id;
  }

  private static String join(String dir, String name) {
    return Paths.get(dir, name).toString();
  }

  private static String parent(String path) {
    Path p = Paths.get(path).getParent();
    return p == null ? path : p.toString();
  }

  private static String fileName(String path) {
    Path name = Paths.get(path).getFileName();
    return name == null ? "" : name.toString();
  }

  /**
   * A path for a message, not escaped: relative to the root, {@code /}-separated ({@code
   * billing/common.schema.haus}, {@code ../vendor/x}), so that messages don't show the absolute
   * paths of users' directories; {@code classpath:prefix} for a package of classpath resources in
   * a jar; the path as it is before the root is known.
   */
  String display(String path) {
    String label = labels.get(path);
    if (label != null) {
      return label;
    }
    if (root != null) {
      try {
        Path p = Paths.get(path);
        if (p.isAbsolute()) {
          String rel = Paths.get(root).relativize(p).toString().replace(java.io.File.separatorChar, '/');
          return rel.isEmpty() ? "." : rel;
        }
      } catch (IllegalArgumentException e) {
        // On another drive (Windows), or no path: as it is.
      }
    }
    return path;
  }

  /** {@link #display} escaped, for a message. */
  String show(String path) {
    return shown(display(path));
  }

  /** The directory of a schema file, for a message: the package's, for a package's schema.haus. */
  String showDirOf(String schemaPath) {
    FoundPackage pkg = packageSchemas.get(schemaPath);
    return show(pkg != null ? pkg.dir : parent(schemaPath));
  }

  /** The most characters of a path that a message shows (spec §9, item 2). */
  private static final int SHOWN_PATH = 256;

  /**
   * A path for a message, as given, with its control and bidirectional characters escaped, and at
   * most 256 characters as shown: a longer one is cut to whole characters, never inside an escape,
   * and marked with {@code …} (spec §9, item 2).
   */
  static String shown(String path) {
    StringBuilder b = new StringBuilder();
    int shown = 0;
    int cut = -1; // the length of b where the path is cut if it is too long
    for (int i = 0; i < path.length(); ) {
      int cp = path.codePointAt(i);
      int before = b.length();
      if (Scan.needsEscape(cp) || cp == 0x61C || cp == 0x200E || cp == 0x200F) {
        Quoting.appendUnicodeEscape(b, cp);
      } else {
        b.appendCodePoint(cp);
      }
      shown += b.codePointCount(before, b.length());
      if (cut < 0 && shown > SHOWN_PATH - 1) {
        cut = before;
      }
      if (shown > SHOWN_PATH) {
        b.setLength(cut);
        return b.append('…').toString();
      }
      i += Character.charCount(cp);
    }
    return b.toString();
  }

  /**
   * Why a file operation failed, for a message: the system's reason, without the path (which the
   * message shows escaped).
   */
  static String describe(IOException e) {
    if (e instanceof NoSuchFileException) {
      return "no such file or directory";
    }
    if (e instanceof AccessDeniedException) {
      return "permission denied";
    }
    if (e instanceof NotDirectoryException) {
      return "not a directory";
    }
    if (e instanceof FileSystemLoopException) {
      return "too many levels of symbolic links";
    }
    if (e instanceof FileSystemException f && f.getReason() != null) {
      return f.getReason();
    }
    return "it can't be read";
  }

  // ── errors ──

  private static HausException notFound(String why) {
    return HausException.of(ErrorCode.IMPORT_NOT_FOUND, why);
  }

  private static HausException outsideRoot(String why) {
    return HausException.of(ErrorCode.IMPORT_OUTSIDE_ROOT, why);
  }

  /** file-too-large, of the file {@code shown} (escaped). */
  private static HausException tooLarge(String shown, long size) {
    return HausException.of(ErrorCode.FILE_TOO_LARGE, shown + " has " + size + " bytes, more than 1 MiB; it is not read");
  }

  /** {@link #inFile(HausException, String)} with the entry file, relative to the root. */
  HausException inFile(HausException e) {
    return entry == null ? e : inFile(e, entry);
  }

  /**
   * The error in the file at path (as messages show it), for an error of the root file.
   * HausException has no file of its own: an error at a place in the text gets the shown path in
   * front of its reason ({@code 3:5: app.schema.haus: reason}); an error without a place is
   * returned as it is, as every such error of these files names its file already. Idempotent.
   */
  static HausException inFile(HausException e, String path) {
    String prefix = shown(path) + ": ";
    if (e.line() == 0 || e.reason().startsWith(prefix)) {
      return e;
    }
    return new HausException(e.code(), prefix + e.reason(), e.line(), e.column(), e.path(), e.expected(), e.found());
  }

  /** {@code duplicate-package}: two packages with one name, shown relative to the root. */
  HausException duplicate(FoundPackage a, FoundPackage b) {
    return duplicate(a.manifest, display(a.dir), b.manifest, display(b.dir));
  }

  /** {@code duplicate-package}: two packages with one name, in the directories shown (not escaped yet). */
  static HausException duplicate(Manifest a, String aDir, Manifest b, String bDir) {
    String copies = a.version().equals(b.version())
        ? " (two copies of " + Quoting.forMessage(a.version()) + " whose files or imports differ)"
        : "";
    return HausException.of(ErrorCode.DUPLICATE_PACKAGE, "two packages are called " + Quoting.forMessage(a.name()) + ": "
        + Quoting.forMessage(a.version()) + " in " + shown(aDir) + " and " + Quoting.forMessage(b.version()) + " in "
        + shown(bDir) + copies);
  }
}
