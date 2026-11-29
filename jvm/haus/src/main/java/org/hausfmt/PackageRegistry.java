package org.hausfmt;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The packages of one compile, one per name (spec/packages.md §3): the official ones built in, and
 * those the sources were given, with the bundles they hold. It reads no file.
 */
final class PackageRegistry {
  private final Map<String, SchemaPackage> byName = new LinkedHashMap<>();
  /** The subdirectories of folders that are no packages, named when an import isn't found. */
  private final List<SchemaPackage> skipped = new ArrayList<>();
  private final SchemaFiles files;

  /**
   * Collects the packages given and checks one package per name: two with one name are {@code
   * duplicate-package} unless their texts are the same, but that a package given by its directory
   * comes before one found in a folder; a package with an official package's name must be the
   * built-in one. A rule supplied for a type the package's manifest gives no rule, or for an
   * official package, is a mistake of the configuration ({@link IllegalArgumentException}).
   */
  PackageRegistry(List<SchemaPackage> given, SchemaFiles files) {
    this.files = files;
    for (SchemaPackage p : SchemaPackage.official()) {
      byName.put(p.name(), p);
    }
    List<SchemaPackage> all = new ArrayList<>();
    collect(given, all, Collections.newSetFromMap(new IdentityHashMap<>()));
    // Packages given by their directories or as values first: they come before those found in folders.
    all.sort(Comparator.comparing(p -> p.inFolder));
    for (SchemaPackage p : all) {
      if (p.skipped != null) {
        skipped.add(p);
        continue;
      }
      checkSupplied(p);
      SchemaPackage old = byName.get(p.name());
      if (old == null) {
        byName.put(p.name(), p);
      } else if (old.official) {
        if (!p.sameTexts(old)) {
          throw HausException.of(ErrorCode.DUPLICATE_PACKAGE, Quoting.forMessage(p.name())
              + " is an official package, built in: a package given with its name must be the built-in one, "
              + Quoting.forMessage(old.version()) + ", and " + Quoting.forMessage(p.version()) + " in "
              + SchemaFiles.shown(where(p)) + " is not (an official package can't be replaced)");
        }
        byName.put(p.name(), old.merged(p));
      } else if (p.sameTexts(old)) {
        byName.put(p.name(), old.merged(p));
      } else if (!(p.inFolder && !old.inFolder && old.found.dir != null)) {
        // A package given by its directory is used instead of one found in a folder; nothing else.
        throw SchemaFiles.duplicate(old.found.manifest, where(old), p.found.manifest, where(p));
      }
    }
  }

  private static void collect(List<SchemaPackage> ps, List<SchemaPackage> out, Set<SchemaPackage> seen) {
    for (SchemaPackage p : ps) {
      if (seen.add(p)) {
        out.add(p);
        collect(p.dependencies, out, seen);
      }
    }
  }

  /** The rules the program supplies are for types the manifest gives a rule, of a package not official. */
  private static void checkSupplied(SchemaPackage p) {
    if (!p.supplied) {
      return;
    }
    if (p.official) {
      throw new IllegalArgumentException("the rules of " + p.name() + " are built in: an official package's rule "
          + "can't be supplied (take it shape-only to check your own)");
    }
    Map<String, String> declared;
    try {
      declared = p.found.manifest.rules();
    } catch (HausException e) {
      return; // a broken rules field: package-manifest, when a schema reaches the package
    }
    for (String type : p.rules.keySet()) {
      if (!declared.containsKey(type)) {
        throw new IllegalArgumentException("a rule is supplied for " + type + " of " + p.name()
            + ", but the package's manifest gives " + type + " no rule"
            + (declared.isEmpty() ? "" : " (it gives " + String.join(", ", declared.keySet()) + ")"));
      }
    }
  }

  /** A package's place, for a message. */
  String where(SchemaPackage p) {
    if (p.official) {
      return "this library";
    }
    if (p.label != null) {
      return p.label;
    }
    return files.display(p.found.dir);
  }

  /** The package called {@code name}, or null. */
  SchemaPackage get(String name) {
    return byName.get(name);
  }

  /** The schema of the package called {@code name}, to import: its text, read when it was given. */
  SchemaFiles.Source open(String name) {
    SchemaPackage p = byName.get(name);
    if (p == null) {
      StringBuilder why = new StringBuilder("package ").append(name).append(" is not among the packages given (give it ")
          .append("with Sources.withPackage: a package value, or one read with SchemaPackage.read or readFolder)");
      if (!skipped.isEmpty()) {
        why.append("; packages in the folders given that could not be read: ");
        for (int i = 0; i < skipped.size(); i++) {
          SchemaPackage s = skipped.get(i);
          why.append(i > 0 ? ", " : "").append(SchemaFiles.shown(s.label)).append(" (").append(s.skipped.reason()).append(')');
        }
      }
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, why.toString());
    }
    if (p.label != null) {
      files.label(p.key, p.label + "/" + SchemaFiles.SCHEMA_FILE);
      if (p.found.dir != null) {
        files.label(p.found.dir, p.label);
      }
    }
    String text = files.schemaText(p.schema, p.key, SchemaFiles.Kind.PACKAGE_SCHEMA,
        () -> name + " has no " + SchemaFiles.SCHEMA_FILE + " next to its manifest ("
            + SchemaFiles.shown(where(p)) + ")");
    files.notePackage(p.key, p.found);
    return new SchemaFiles.Source(p.key, text, p.found);
  }
}
