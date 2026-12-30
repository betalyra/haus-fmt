package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

/**
 * The rules conformance suite (test-suite/rules, test-suite/rules/formats.md, Appendix A), in process: every
 * section of every {@code cases/*.batch} file through {@link RuleRunner#run}, its output compared
 * line by line with the expected one, as {@code check.ts} compares a runner's.
 */
class RulesSuiteTest {
  private static final Path ROOT = Path.of(System.getProperty("haus.root"), "test-suite", "rules");

  /** One section of a batch file: its rules file, its cases, its expected output. */
  private static final class Section {
    final String title;
    byte[] rules;
    final List<String> rulesLines = new ArrayList<>();
    final List<String> hexLines = new ArrayList<>();
    final List<String> cases = new ArrayList<>();
    final List<String> expected = new ArrayList<>();

    Section(String title) {
      this.title = title;
    }
  }

  @TestFactory
  Stream<DynamicTest> batches() throws IOException {
    List<Path> files = new ArrayList<>();
    try (Stream<Path> s = Files.list(ROOT.resolve("cases"))) {
      s.filter(p -> p.toString().endsWith(".batch")).sorted().forEach(files::add);
    }
    return files.stream().map(f -> DynamicTest.dynamicTest(f.getFileName().toString(), () -> run(f)));
  }

  private static void run(Path file) throws IOException {
    List<Section> sections = parse(file);
    List<String> failures = new ArrayList<>();
    for (int k = 0; k < sections.size(); k++) {
      Section s = sections.get(k);
      String id = String.format("%05d", k);
      String out = RuleRunner.run(id, s.rules, body(s.cases).getBytes(StandardCharsets.UTF_8));
      List<String> got = new ArrayList<>();
      for (String line : out.split("\n")) {
        if (!line.isBlank()) {
          got.add(line);
        }
      }
      if (!got.equals(s.expected)) {
        failures.add("[" + k + "] " + s.title + "\n  want " + s.expected + "\n  got  " + got);
      }
    }
    assertEquals(List.of(), failures, file.getFileName() + ": " + failures.size() + " of " + sections.size()
        + " sections differ");
  }

  private static List<Section> parse(Path file) throws IOException {
    List<Section> sections = new ArrayList<>();
    Section cur = null;
    List<String> into = null;
    for (String raw : Files.readString(file).split("\n", -1)) {
      String line = raw.endsWith("\r") ? raw.substring(0, raw.length() - 1) : raw;
      if (line.startsWith("=== ")) {
        String marker = line.substring(4);
        if (marker.startsWith("rules-file ")) {
          cur = new Section(marker);
          cur.rules = Files.readAllBytes(ROOT.resolve(marker.substring("rules-file ".length()).trim()));
          sections.add(cur);
          into = null;
        } else if (marker.startsWith("rules-hex")) {
          cur = new Section(marker);
          sections.add(cur);
          into = cur.hexLines;
        } else if (marker.startsWith("rules")) {
          cur = new Section(marker);
          sections.add(cur);
          into = cur.rulesLines;
        } else if (marker.equals("cases")) {
          into = cur.cases;
        } else if (marker.equals("expected")) {
          into = cur.expected;
        }
        continue;
      }
      if (into != null) {
        if (into == cur.expected) {
          if (!line.isBlank()) {
            into.add(line);
          }
        } else {
          into.add(line);
        }
      }
    }
    for (Section s : sections) {
      if (s.rules == null) {
        s.rules = s.hexLines.isEmpty() ? body(s.rulesLines).getBytes(StandardCharsets.UTF_8)
            : RuleRunner.unhex(String.join("", s.hexLines).replaceAll("\\s", ""));
      }
    }
    return sections;
  }

  /** A body: its lines, trailing blank lines left out, each ended by a line break. */
  private static String body(List<String> lines) {
    int end = lines.size();
    while (end > 0 && lines.get(end - 1).isBlank()) {
      end--;
    }
    StringBuilder b = new StringBuilder();
    for (String l : lines.subList(0, end)) {
      b.append(l).append('\n');
    }
    return b.toString();
  }
}
