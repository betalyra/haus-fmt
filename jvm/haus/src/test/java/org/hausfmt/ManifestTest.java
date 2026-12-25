package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;
import org.junit.jupiter.api.io.TempDir;

/**
 * Manifests, package names and versions, packages as values (plain data, directories, folders,
 * classpath resources), sources, and codecs on a compiled schema (spec/packages.md); the package
 * suite tests the files through {@code Schema.compile}.
 */
class ManifestTest {
  @TempDir Path temp;

  private static byte[] utf8(String s) {
    return s.getBytes(StandardCharsets.UTF_8);
  }

  private static void write(Path path, String text) {
    try {
      Files.createDirectories(path.getParent());
      Files.write(path, utf8(text));
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  /** Writes a package: its manifest and schema.haus. */
  private static Path pkg(Path dir, String name, String version, String schema) {
    write(dir.resolve("package.haus"), "{ name: \"" + name + "\", version: \"" + version + "\" }");
    write(dir.resolve("schema.haus"), schema);
    return dir;
  }

  private static HausException fails(String code, Executable run) {
    HausException e = assertThrows(HausException.class, run);
    assertEquals(code, e.code().code(), e.getMessage());
    return e;
  }

  // ── manifests ──

  @Test
  void parsesAManifest() {
    Manifest m = Manifest.parse(utf8("{ name: \"@haus-fmt/money\", version: \"1.2.0\", description: \"x\" }"));
    assertEquals("@haus-fmt/money", m.name());
    assertEquals("1.2.0", m.version());
    assertEquals("1", m.major());
    assertEquals("@haus-fmt/money@1", m.id());
    assertEquals("0", Manifest.parse(utf8("{ version: \"0.3.0-rc.1+build.7\", name: \"@a/b\" }")).major());
  }

  @Test
  void rejectsInvalidManifests() {
    for (String text : new String[] {
      "",
      "{ name: \"@acme/common\", version: \"1.0.0\" }, { name: \"@acme/common\", version: \"1.0.0\" }",
      "[\"@acme/common\", \"1.0.0\"]",
      "{ name: \"@Acme/Common\", version: \"1.0.0\" }",
      "{ name: \"@acme/common\", version: \"1.0\" }",
      "{ name: \"@acme/common\", version: \"v1.0.0\" }",
      "{ name: \"@acme/common\", version: \"1\\u{662}.0.0\" }",
      "{ name: \"@acme/common\\n\", version: \"1.0.0\" }",
      "{ name: \"@acme/common\", version: \"1.0.0\\n\" }",
      "{ name: Name(\"@acme/common\"), version: \"1.0.0\" }",
      "{ name: \"@acme/common\" }",
      "{ version: \"1.0.0\" }",
      "{ name: \"@acme/.common\", version: \"1.0.0\" }",
      "{ name: \"@acme/common\" ",
    }) {
      fails("package-manifest", () -> Manifest.parse(utf8(text)));
    }
    byte[] big = utf8("{ name: \"@a/b\", version: \"1.0.0\" }" + " ".repeat(64 << 10));
    assertTrue(fails("package-manifest", () -> Manifest.parse(big)).reason().contains("more than 64 KiB"));
  }

  @Test
  void quotesWhatItRejects() {
    String reason = fails("package-manifest",
        () -> Manifest.parse(utf8("{ name: \"@acme/\\u{202E}" + "x".repeat(60) + "\", version: \"1.0.0\" }"))).reason();
    assertTrue(reason.startsWith("\"@acme/\\u{202E}xxx"), reason);
    assertTrue(reason.contains("…\" is not a package name"), reason);
  }

  @Test
  void packageNames() {
    for (String ok : new String[] {"@acme/common", "@haus-fmt/money", "@0/1", "@a.b/c_d-e", "@a/" + "x".repeat(211)}) {
      assertTrue(Manifest.isPackageName(ok), ok);
    }
    for (String bad : new String[] {
      "acme/common", "@acme", "@acme/", "@/common", "@Acme/common", "@acme/Common", "@acme/common/x",
      "@acme/-common", "@acme/.common", "@acme/_common", "@node_modules/x", "@acme/node_modules",
      "@acme/com mon", "@acme/cömmon", "@a/" + "x".repeat(212),
    }) {
      assertFalse(Manifest.isPackageName(bad), bad);
    }
    assertTrue(Manifest.isPackageName("@acme/node_modules2"));
  }

  @Test
  void semanticVersions() {
    for (String ok : new String[] {
      "0.0.0", "1.2.3", "10.20.30", "1.0.0-rc.1", "1.0.0-0a", "1.0.0-x-y.0", "1.0.0+build.5", "1.0.0+001",
      "1.0.0-rc.1+build.5", "18446744073709551616.0.0",
    }) {
      assertTrue(Manifest.isSemver(ok), ok);
    }
    for (String bad : new String[] {
      "", "1", "1.0", "1.0.0.0", "01.0.0", "1.00.0", "v1.0.0", "1.0.0-", "1.0.0+", "1.0.0-01", "1.0.0-rc..1",
      "1.0.0-rc_1", "1.0.0+b_1", " 1.0.0", "1.0.0 ", "1.٢.0", "1.0.0-rc.1 do-not-print",
    }) {
      assertFalse(Manifest.isSemver(bad), bad);
    }
  }

  // ── packages as values (spec/packages.md §2, §3) ──

  private static final String COMMON = "{ name: \"@acme/common\", version: \"1.2.0\" }";
  private static final String ADDRESS = "type Address = { city: String }";
  private static final String APP = "import @acme/common@1 (Address)\ntype Root = Address";

  private static List<String> names(Schema s) {
    return s.packages().stream().map(p -> p.name() + "@" + p.version()).toList();
  }

  @Test
  void packagesOfPlainData() {
    HausPackage common = HausPackage.of(COMMON, ADDRESS);
    assertEquals("@acme/common", common.name());
    assertEquals("1.2.0", common.version());
    assertTrue(common.dir().isEmpty());
    fails("package-manifest", () -> HausPackage.of("{ name: \"acme\" }", ""));
    fails("file-too-large", () -> HausPackage.of(COMMON, " ".repeat((1 << 20) + 1)));
    assertEquals(List.of("@acme/common@1.2.0"), names(Schema.compile(Sources.of(APP).withPackage(common))));
    // Other texts with one name are two packages with one name; the same texts are one package.
    HausPackage other = HausPackage.of(COMMON, "type Address = { town: String }");
    fails("duplicate-package", () -> Schema.compile(Sources.of("type A = Int").withPackage(common, other)));
    Schema.compile(Sources.of(APP).withPackage(common, HausPackage.of(COMMON, ADDRESS)));
    // A package not given is not found, and the message says how to give one.
    HausException e = fails("import-not-found", () -> Schema.parse(APP));
    assertTrue(e.getMessage().contains("withPackage"), e.getMessage());
  }

  @Test
  void bundlesCarryTheirDependencies() {
    HausPackage orders = HausPackage.of("{ name: \"@acme/orders\", version: \"1.0.0\" }",
        "import @acme/common@1 (Address)\ntype Order = { to: Address }").withDependencies(HausPackage.of(COMMON, ADDRESS));
    Schema s = Schema.compile(Sources.of("import @acme/orders@1 (Order)\ntype Root = Order").withPackage(orders));
    assertEquals(List.of("@acme/common@1.2.0", "@acme/orders@1.0.0"), names(s));
  }

  @Test
  void theOfficialPackagesAreBuiltIn() {
    Schema s = Schema.parse("import @haus-fmt/money@1 (Money)\ntype Price = Money");
    assertEquals("@haus-fmt/money", s.packages().get(0).name());
    assertTrue(s.packages().get(0).isOfficial());
    // A copy that differs can't replace one, also when no schema imports it.
    HausPackage fake = HausPackage.of("{ name: \"@haus-fmt/money\", version: \"1.0.1\" }", "type Money = String");
    HausException e = fails("duplicate-package", () -> Schema.compile(Sources.of("type A = Int").withPackage(fake)));
    assertTrue(e.getMessage().contains("official"), e.getMessage());
    // Its rule, in its schema, is checked on every value.
    HausException r = fails("rule-rejected", () -> s.decode("Price", Haus.parse("Money(19.90, Bitcoin)")));
    assertEquals("@haus-fmt/money@1#Currency", r.type());
    assertEquals("a currency is three capital letters A-Z, without payload", r.reason());
    assertEquals("$[1]", r.path());
    assertFalse(r.toJson().contains("\"rule\""), r.toJson());
  }

  @Test
  void rulesOfOtherPackagesAreInTheirSchemas() {
    HausPackage codes = HausPackage.of("{ name: \"@acme/codes\", version: \"1.0.0\" }", """
        type Code = closed < Code String >
          by "test"
          where Code(s): len(s) <= 3 otherwise "at most 3 characters"
          ok  Code("abc")
          bad Code("abcd")
        """);
    String app = "import @acme/codes@1 (Code)\ntype Root = { code: Code, pin: Secret Code }";
    Schema s = Schema.compile(Sources.of(app).withPackage(codes));
    s.decode("Root", Haus.parse("{ code: Code(\"abc\"), pin: Code(\"123\") }"));
    HausException r = fails("rule-rejected", () -> s.decode("Root", Haus.parse("{ code: Code(\"abcd\"), pin: Code(\"123\") }")));
    assertEquals("$.code", r.path());
    assertEquals("@acme/codes@1#Code", r.type());
    assertEquals("at most 3 characters", r.reason());
    HausException secret = fails("invalid-secret",
        () -> s.decode("Root", Haus.parse("{ code: Code(\"abc\"), pin: Code(\"1234\") }")));
    assertNull(secret.type());
    assertFalse(secret.getMessage().contains("1234"), secret.getMessage());
    fails("cannot-encode", () -> s.type("Root").encode(Haus.parse("{ code: Code(\"abcd\"), pin: Code(\"123\") }")));
  }

  @Test
  void theRulesFieldIsRejectedWhereACompileReachesThePackage() {
    // Read without an error: the field is reported by the compile that reaches the package.
    HausPackage codes = HausPackage.of("{ name: \"@acme/codes\", version: \"1.0.0\", rules: { \"Code\": \"iso\" } }",
        "type Code = < >");
    Schema.compile(Sources.of("type A = Int").withPackage(codes));
    HausException e = fails("package-manifest",
        () -> Schema.compile(Sources.of("import @acme/codes@1 (Code)\ntype Root = Code").withPackage(codes)));
    assertTrue(e.getMessage().contains("@acme/codes") && e.getMessage().contains("rules"), e.getMessage());
    // A package's own schema.haus as the entry file, with the field in its manifest.
    pkg(temp.resolve("codes"), "@acme/codes", "1.0.0", "type Code = < >");
    write(temp.resolve("codes/package.haus"), "{ name: \"@acme/codes\", version: \"1.0.0\", rules: {} }");
    fails("package-manifest", () -> Schema.load(temp.resolve("codes/schema.haus")));
  }

  @Test
  void theFormerUuidPackageIsAStandardModule() {
    // spec §13.2: an import of @haus-fmt/uuid says to import std/uuid.
    HausException e = fails("import-not-found", () -> Schema.parse("import @haus-fmt/uuid@1 (Uuid)\ntype Id = Uuid"));
    assertTrue(e.getMessage().contains("import std/uuid"), e.getMessage());
    Schema s = Schema.parse("import std/uuid (Uuid)\ntype Id = Uuid");
    assertEquals("std/uuid#Uuid", s.imported().get(0).id());
    Value nil = Haus.parse("Uuid(\"00000000-0000-0000-0000-000000000000\")");
    assertEquals(nil, s.decode("Id", nil).value());
    HausException r = fails("rule-rejected", () -> s.decode("Id", Haus.parse("Uuid(\"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57\")")));
    assertEquals("std/uuid#Uuid", r.type());
    assertEquals("$", r.path());
    HausException unknown = assertThrows(HausException.class, () -> Schema.parse("type Id = Uuid"));
    assertTrue(unknown.getMessage().contains("import std/uuid (Uuid)"), unknown.getMessage());
  }

  @Test
  void readingIsSeparateFromCompiling() {
    pkg(temp.resolve("vendor/common"), "@acme/common", "1.0.0", ADDRESS);
    write(temp.resolve("app/a.schema.haus"), "import ./b (B)\nimport @acme/common@1 (Address)\ntype A = { b: B, home: Address }");
    write(temp.resolve("app/b.schema.haus"), "type B = Int");
    Sources sources = Sources.read(temp.resolve("app/a.schema.haus")).withPackage(HausPackage.read(temp.resolve("vendor/common")));
    assertEquals("a.schema.haus", sources.entry().orElseThrow());
    // Files changed after reading change nothing: a compile reads none.
    write(temp.resolve("app/b.schema.haus"), "type B = ???");
    write(temp.resolve("vendor/common/schema.haus"), "???");
    Value v = Haus.parse("{ b: 1, home: { city: \"Lisbon\" } }");
    assertEquals(v, Schema.compile(sources).decode("A", v).value());
    fails("import-not-found", () -> HausPackage.read(temp.resolve("missing")));
    fails("import-not-found", () -> Sources.read(temp.resolve("missing.schema.haus")));
  }

  /**
   * Spec §13.3, packages.files.read-once, within a call that reads: files changed between the uses
   * of what it read change nothing, and a directory reached by several names is read once.
   */
  @Test
  void aCallReadsEachFileOnce() throws IOException {
    // The entry file and the files imports reach, each imported again after it changed.
    Path a = temp.resolve("app/a.schema.haus");
    write(a, "type A = Int");
    write(temp.resolve("app/b.schema.haus"), "type B = Int");
    SchemaFiles files = new SchemaFiles();
    String entry = files.rootSource(a.toString())[0];
    assertEquals("type B = Int", files.openRelative("./b", entry).text);
    write(a, "type A = String");
    write(temp.resolve("app/b.schema.haus"), "type B = String");
    assertEquals("type A = Int", files.openRelative("./a", entry).text);
    assertEquals("type B = Int", files.openRelative("./b", entry).text);

    // A folder with a package, a link to it, and a link to one elsewhere: two directories, two reads.
    pkg(temp.resolve("schemas/a"), "@acme/a", "1.0.0", "type A = Int");
    pkg(temp.resolve("vendor/v"), "@acme/v", "1.0.0", "type V = Int");
    write(temp.resolve("vendor/bad/package.haus"), "{ name: \"bad\" }");
    for (String[] link : new String[][] {{"b", "../schemas/a"}, {"c", "../vendor/v"}, {"d", "../vendor/v"},
        {"e", "../vendor/bad"}, {"f", "../vendor/bad"}}) {
      Files.createSymbolicLink(temp.resolve("schemas").resolve(link[0]), Path.of(link[1]));
    }
    List<HausPackage> folder = HausPackage.readFolder(temp.resolve("schemas"));
    assertEquals(List.of("@acme/a", "@acme/a", "@acme/v", "@acme/v", "", ""), folder.stream().map(HausPackage::name).toList());
    // Each read makes an object of its own, so the same one is one read.
    assertSame(folder.get(0).schema, folder.get(1).schema);
    assertSame(folder.get(0).found, folder.get(1).found);
    assertSame(folder.get(2).schema, folder.get(3).schema);
    assertSame(folder.get(4).skipped, folder.get(5).skipped);
    assertEquals("schemas/f", folder.get(5).label.replace('\\', '/'), "named as the folder has it");
    Schema.compile(Sources.of("import @acme/a (A)\nimport @acme/v (V)\ntype R = { a: A, v: V }").withPackages(folder));
  }

  /**
   * Reading is a step of its own, so a program that reads a package twice has two values. When its
   * files changed in between, a compile given both uses one of them whole or fails: it never takes
   * the manifest of one and the schema of the other, and it reads neither again.
   */
  @Test
  void aCompileNeverMixesTwoReadsOfAPackage() throws IOException {
    Path dir = temp.resolve("schemas/common");
    String before = "type Address = { city: String }";
    String after = "type Address = { city: Int }";
    String app = "import @acme/common (Address)\ntype A = Address";
    Value old = Haus.parse("{ city: \"Lisbon\" }");

    pkg(dir, "@acme/common", "1.0.0", before);
    HausPackage first = HausPackage.read(dir);
    List<HausPackage> firstFolder = HausPackage.readFolder(temp.resolve("schemas"));
    Files.createDirectories(temp.resolve("links"));
    Files.createSymbolicLink(temp.resolve("links/x"), Path.of("../schemas/common"));
    Sources entry = Sources.read(dir.resolve("schema.haus"));
    // Unchanged, all of them are one package.
    Schema.compile(entry.withPackage(first).withPackages(firstFolder).withPackages(HausPackage.readFolder(temp.resolve("links"))));

    pkg(dir, "@acme/common", "1.1.0", after);
    HausPackage second = HausPackage.read(dir);
    // The directory's comes before a folder's, whichever was read first.
    for (List<HausPackage> folder : List.of(HausPackage.readFolder(temp.resolve("schemas")), HausPackage.readFolder(temp.resolve("links")))) {
      Schema s = Schema.compile(Sources.of(app).withPackages(folder).withPackage(first));
      assertEquals(List.of("@acme/common@1.0.0"), names(s));
      assertEquals(old, s.decode("A", old).value());
      assertEquals(old, Schema.compile(entry.withPackages(folder)).decode("Address", old).value());
    }
    assertEquals(List.of("@acme/common@1.1.0"), names(Schema.compile(Sources.of(app).withPackages(firstFolder).withPackage(second))));
    // Two reads that count alike are two packages.
    fails("duplicate-package", () -> Schema.compile(Sources.of(app).withPackage(first, second)));
    fails("duplicate-package", () -> Schema.compile(entry.withPackage(second)));
  }

  @Test
  void sourcesOfPlainData() {
    Map<String, String> files = Map.of(
        "order.schema.haus", "import ./common/money (Price)\ntype Order = { total: Price }",
        "common/money.schema.haus", "type Price = Decimal",
        "common/up.schema.haus", "import ../../x (X)\ntype U = X",
        "common/lost.schema.haus", "import ./missing (X)\ntype U = X");
    Schema s = Schema.compile(Sources.of("order.schema.haus", files));
    assertEquals("./common/money#Price", s.imported().get(0).id());
    fails("import-outside-root", () -> Schema.compile(Sources.of("common/up.schema.haus", files)));
    fails("import-not-found", () -> Schema.compile(Sources.of("common/lost.schema.haus", files)));
    assertThrows(IllegalArgumentException.class, () -> Sources.of("x.schema.haus", files));
  }

  @Test
  void foldersAndDirectories() {
    pkg(temp.resolve("schemas/common"), "@acme/common", "1.0.0", ADDRESS);
    write(temp.resolve("schemas/broken/package.haus"), "{ name: \"broken\" }");
    pkg(temp.resolve("vendor/common"), "@acme/common", "1.1.0", "type Address = { city: String, zip: String }");
    List<HausPackage> folder = HausPackage.readFolder(temp.resolve("schemas"));
    assertEquals(2, folder.size());
    assertTrue(folder.get(0).skipped().isPresent());
    // A package given by its directory is used instead of one found in a folder, in any order …
    Schema s = Schema.compile(Sources.of(APP).withPackages(folder).withPackage(HausPackage.read(temp.resolve("vendor/common"))));
    assertEquals(List.of("@acme/common@1.1.0"), names(s));
    // … but a package found in a folder replaces no value: two packages with one name.
    fails("duplicate-package", () -> Schema.compile(Sources.of(APP).withPackages(folder).withPackage(HausPackage.of(COMMON, ADDRESS))));
    HausException e = fails("import-not-found", () -> Schema.compile(Sources.of("import @acme/x@1 (X)\ntype R = X").withPackages(folder)));
    assertTrue(e.getMessage().replace('\\', '/').contains("schemas/broken"), e.getMessage());
    fails("import-not-found", () -> HausPackage.readFolder(temp.resolve("missing")));
  }

  @Test
  void packagesAsClasspathResources() throws IOException {
    pkg(temp.resolve("res/schemas/common"), "@acme/common", "1.2.0", ADDRESS);
    try (URLClassLoader loader = new URLClassLoader(new URL[] {temp.resolve("res").toUri().toURL()}, null)) {
      HausPackage common = HausPackage.readResources(loader, "/schemas/common/");
      assertEquals("@acme/common", common.name());
      assertEquals(List.of("@acme/common@1.2.0"), names(Schema.compile(Sources.of(APP).withPackage(common))));
      fails("import-not-found", () -> HausPackage.readResources(loader, "schemas/missing"));
    }
  }

  /**
   * Security round 2, R2-4: a jar's package is read from the jar its manifest is in: a schema.haus
   * or package.json of the same resource name in an earlier entry of the class path isn't used.
   */
  @Test
  void aJarPackageIsReadBesideItsManifest() throws IOException {
    Path jar = temp.resolve("lib.jar");
    try (java.util.jar.JarOutputStream out = new java.util.jar.JarOutputStream(Files.newOutputStream(jar))) {
      for (String[] f : new String[][] {
          {"schemas/common/package.haus", "{ name: \"@acme/common\", version: \"1.2.0\" }"},
          {"schemas/common/schema.haus", ADDRESS}}) {
        out.putNextEntry(new java.util.jar.JarEntry(f[0]));
        out.write(utf8(f[1]));
        out.closeEntry();
      }
    }
    // An earlier entry with another schema.haus and package.json, but no manifest.
    write(temp.resolve("first/schemas/common/schema.haus"), "type Address = Int");
    write(temp.resolve("first/schemas/common/package.json"), "{ \"version\": \"9.9.9\" }");
    URL[] path = {temp.resolve("first").toUri().toURL(), jar.toUri().toURL()};
    try (URLClassLoader loader = new URLClassLoader(path, null)) {
      HausPackage common = HausPackage.readResources(loader, "schemas/common");
      assertEquals("1.2.0", common.version());
      Schema s = Schema.compile(Sources.of(APP).withPackage(common));
      assertEquals(List.of("@acme/common@1.2.0"), names(s));
      // A package given as a tree is used instead of one with its name found in a folder, as one
      // given by its directory is (packages.md §2, packages.explicit.tree-wins), in any order.
      pkg(temp.resolve("folder/common"), "@acme/common", "1.1.0", "type Address = { city: String, zip: String }");
      List<HausPackage> folder = HausPackage.readFolder(temp.resolve("folder"));
      assertEquals(List.of("@acme/common@1.2.0"), names(Schema.compile(Sources.of(APP).withPackages(folder).withPackage(common))));
      assertEquals(List.of("@acme/common@1.2.0"), names(Schema.compile(Sources.of(APP).withPackage(common).withPackages(folder))));
    }
  }

  /** Security round 2, D7: the scope {@code @haus-fmt/} is the official packages' (packages.md §3). */
  @Test
  void theOfficialScopeIsReserved() {
    for (String name : List.of("@haus-fmt/uuid", "@haus-fmt/money2")) {
      HausException e = fails("package-manifest", () -> HausPackage.of("{ name: \"" + name + "\", version: \"1.0.0\" }", ""));
      assertTrue(e.getMessage().contains(name), e.getMessage());
    }
    assertEquals("@haus-fmt/money", Manifest.parse(utf8("{ name: \"@haus-fmt/money\", version: \"1.0.2\" }")).name());
  }

  /** Security round 2, R2-8: a package's directory given absolute is shown relative, never absolute. */
  @Test
  void messagesShowNoAbsolutePaths() throws IOException {
    Path missing = temp.toRealPath().resolve("vendor/missing");
    HausException e = fails("import-not-found", () -> HausPackage.read(missing));
    if (!missing.getRoot().equals(Path.of("").toAbsolutePath().getRoot())) {
      // On Windows the temporary directory can be on another drive than the working directory (CI:
      // C: and D:), where no relative path reaches it: it is shown as the application gave it.
      assertTrue(e.getMessage().contains(missing.toString()), e.getMessage());
      return;
    }
    assertRelative(e);
    assertTrue(e.getMessage().contains("vendor/missing"), e.getMessage());
    write(temp.resolve("bad/package.haus"), "{ name: \"acme\" }");
    assertRelative(fails("package-manifest", () -> HausPackage.read(temp.toRealPath().resolve("bad"))));
    assertRelative(fails("import-not-found", () -> HausPackage.readFolder(missing)));
  }

  /** No path in the message starts at the file system's root: each is relative to the working directory. */
  private static void assertRelative(HausException e) {
    String m = e.getMessage();
    assertFalse(m.startsWith("/") || m.contains(" /") || m.contains("(/"), m);
  }

  /**
   * Spec §13.3, packages.files.walk-by-handle: a link on the path of a relative import is never
   * followed, whether the platform opens a directory in another, as Linux does and macOS on a
   * recent JDK, or each name is checked by its path, as on Windows and on macOS with JDK 17.
   */
  @Test
  void relativeImportsAreWalkedByHandle() throws IOException {
    boolean windows = System.getProperty("os.name", "").startsWith("Windows");
    if (System.getProperty("os.name", "").equals("Linux")) {
      try (java.nio.file.DirectoryStream<Path> d = Files.newDirectoryStream(temp)) {
        assertTrue(d instanceof java.nio.file.SecureDirectoryStream, "SecureDirectoryStream");
      }
    }
    write(temp.resolve("app/main.schema.haus"), "import ./sub/deep/x (X)\ntype R = X");
    write(temp.resolve("app/sub/deep/x.schema.haus"), "type X = Int");
    assertEquals(Haus.parse("1"), Schema.load(temp.resolve("app/main.schema.haus")).decode("R", Haus.parse("1")).value());
    if (!windows) {
      write(temp.resolve("outside/deep/x.schema.haus"), "type X = String");
      Files.move(temp.resolve("app/sub"), temp.resolve("app/old"));
      Files.createSymbolicLink(temp.resolve("app/sub"), temp.resolve("outside"));
      HausException e = fails("import-not-found", () -> Schema.load(temp.resolve("app/main.schema.haus")));
      assertTrue(e.getMessage().contains("symbolic link"), e.getMessage());
    }
  }

  @Test
  void codecsGoOnTheCompiledSchema() {
    Schema s = Schema.parse("type Log = Stream Entry\ntype Entry = { at: Int }\ntype Pair a = { a: a }");
    // The schema is text: its types' ids are ./schema#Name (spec §13.3), taken by name.
    String log = s.type("Log").id();
    String entry = s.type("Entry").id();
    assertEquals("./schema#Entry", entry);
    IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> s.withCodec(codec(log)));
    assertTrue(e.getMessage().contains("Log is a Stream: set the codec for Entry"), e.getMessage());
    assertThrows(IllegalArgumentException.class, () -> s.withCodec(codec("./schema#Pair")));
    assertThrows(IllegalArgumentException.class, () -> s.withCodec(codec("prelude#Maybe")));
    assertThrows(IllegalArgumentException.class, () -> s.withCodec(codec(entry), codec(entry)));
    assertThrows(IllegalArgumentException.class, () -> s.withCodec(codec(entry)).withCodec(codec(entry)));
    Schema typo = s.withCodec(codec("Entry"));
    assertEquals(List.of(ErrorCode.UNUSED_CODEC), typo.warnings().stream().map(HausException::code).toList());
    assertTrue(s.warnings().isEmpty());
    assertSame(s.withCodec(codec(entry)).codecs().get(entry).typeId(), entry);
  }

  private static Codec<Value> codec(String id) {
    return Codec.of(id, Value.class, v -> v, v -> v);
  }
}
