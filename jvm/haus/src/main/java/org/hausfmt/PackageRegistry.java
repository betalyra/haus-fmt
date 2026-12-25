package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The packages of one compile, one per name (spec/packages.md §3): the official ones built in, and
 * those the sources were given, with the bundles they hold. It reads no file.
 */
final class PackageRegistry {
  /** The former official package whose type is std/uuid's now (spec §13.2). */
  private static final String FORMER_UUID = "@haus-fmt/uuid";

  private final Map<String, HausPackage> byName = new LinkedHashMap<>();
  /** The subdirectories of folders that are no packages, named when an import isn't found. */
  private final List<HausPackage> skipped = new ArrayList<>();
  private final SchemaFiles files;

  /**
   * Collects the packages given and checks one package per name: two with one name are {@code
   * duplicate-package} unless their texts are the same, but that a package given by its directory
   * comes before one found in a folder; a package with an official package's name must be the
   * built-in one. Their files and the {@code bytes} of the sources' are within what a build has together.
   */
  PackageRegistry(List<HausPackage> given, SchemaFiles files, long bytes) {
    this.files = files;
    for (HausPackage p : HausPackage.official()) {
      byName.put(p.name(), p);
    }
    List<HausPackage> all = collect(given);
    // A directory given twice is read once (spec §13.3, packages.files.read-once).
    Set<String> counted = new HashSet<>();
    SchemaFiles.checkTexts(bytes + all.stream().filter(p -> counted.add(p.key)).mapToLong(p -> p.bytes).sum());
    // Packages given by their directories or as values first: they come before those found in folders.
    all.sort(Comparator.comparing(p -> p.inFolder));
    for (HausPackage p : all) {
      if (p.skipped != null) {
        skipped.add(p);
        continue;
      }
      HausPackage old = byName.get(p.name());
      if (old == null) {
        byName.put(p.name(), p);
      } else if (old.official) {
        if (!p.sameTexts(old)) {
          throw HausException.of(ErrorCode.DUPLICATE_PACKAGE, Quoting.forMessage(p.name())
              + " is an official package, built in: a package given with its name must be the built-in one, "
              + Quoting.forMessage(old.version()) + ", and " + Quoting.forMessage(p.version()) + " in "
              + SchemaFiles.shown(where(p)) + " is not (an official package can't be replaced)");
        }
      } else if (!p.sameTexts(old) && !(p.inFolder && !old.inFolder && old.found.dir != null)) {
        // A package given by its directory is used instead of one found in a folder; nothing else.
        throw SchemaFiles.duplicate(old.found.manifest, where(old), p.found.manifest, where(p));
      }
    }
  }

  /** The packages given and those their bundles hold, each once, a bundle's after it. */
  private static List<HausPackage> collect(List<HausPackage> given) {
    Set<HausPackage> seen = Collections.newSetFromMap(new IdentityHashMap<>());
    List<HausPackage> out = new ArrayList<>();
    ArrayDeque<Iterator<HausPackage>> work = new ArrayDeque<>(List.of(given.iterator()));
    while (!work.isEmpty()) {
      if (!work.peek().hasNext()) {
        work.pop();
        continue;
      }
      HausPackage p = work.peek().next();
      if (seen.add(p)) {
        out.add(p);
        work.push(p.dependencies.iterator());
      }
    }
    return out;
  }

  /** A package's place, for a message. */
  String where(HausPackage p) {
    if (p.official) {
      return "this library";
    }
    if (p.label != null) {
      return p.label;
    }
    return files.display(p.found.dir);
  }

  /** The package called {@code name}, or null. */
  HausPackage get(String name) {
    return byName.get(name);
  }

  /**
   * The schema of the package called {@code name}, to import: its text, read when it was given.
   * Its manifest is checked as one a compile reaches ({@link Manifest#checkReached}).
   */
  SchemaFiles.Source open(String name) {
    HausPackage p = byName.get(name);
    if (p == null) {
      StringBuilder why = new StringBuilder("package ").append(name);
      if (name.equals(FORMER_UUID)) {
        // spec §13.2: the former package's types are a standard module's now.
        why.append(" is not among the packages given: it became the standard module std/uuid, so import std/uuid ")
            .append("instead, with the same types");
      } else {
        why.append(" is not among the packages given (give it with Sources.withPackage: a package value, or one ")
            .append("read with HausPackage.read or readFolder)");
      }
      if (!skipped.isEmpty()) {
        why.append("; packages in the folders given that could not be read: ");
        for (int i = 0; i < Math.min(skipped.size(), 10); i++) {
          HausPackage s = skipped.get(i);
          why.append(i > 0 ? ", " : "").append(SchemaFiles.shown(s.label)).append(" (").append(s.skipped.reason()).append(')');
        }
        if (skipped.size() > 10) {
          why.append(" and ").append(skipped.size() - 10).append(" more");
        }
      }
      throw HausException.of(ErrorCode.IMPORT_NOT_FOUND, why.toString());
    }
    p.found.manifest.checkReached();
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
