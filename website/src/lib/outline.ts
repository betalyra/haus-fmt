/**
 * The docs' table of contents: the sidebar (astro.config.mjs), and the index for coding agents (/llms.txt), which adds
 * each page's description. A page that isn't here is in neither.
 */
export interface Entry {
  readonly label: string;
  /** A page of the docs, by its id. */
  readonly slug?: string;
  /** Another page of the site. */
  readonly link?: string;
}

export interface Group {
  readonly label: string;
  readonly items: readonly Entry[];
}

export const outline: readonly Group[] = [
  {
    label: "Start",
    items: [
      { label: "Welcome", slug: "docs" },
      { label: "Quick start", slug: "docs/quick-start" },
      { label: "With a coding agent", slug: "docs/using-agents" },
      { label: "A tour of haus", slug: "docs/tour" },
      { label: "Coming from JSON", slug: "docs/from-json" },
      { label: "Cheat sheet", slug: "docs/cheat-sheet" },
      { label: "Install", slug: "docs/install" },
    ],
  },
  {
    label: "Guides",
    items: [
      { label: "Writing a schema", slug: "docs/schemas" },
      { label: "Your first rule", slug: "docs/tours/rules" },
      { label: "What haus checks", slug: "docs/checks" },
      { label: "From schema to code", slug: "docs/tours/typed" },
      { label: "Evolving your data", slug: "docs/tours/evolving" },
      { label: "Logs and streams", slug: "docs/tours/streams" },
      { label: "Time and money", slug: "docs/tours/time-money" },
      { label: "Config and secrets", slug: "docs/tours/secrets" },
      { label: "Hashing", slug: "docs/tours/hashing" },
      { label: "Sharing your types", slug: "docs/packages" },
    ],
  },
  {
    label: "Types",
    items: [
      { label: "Where types come from", slug: "docs/types" },
      { label: "Built-in types", slug: "docs/types/built-in" },
      { label: "std/time", slug: "docs/types/time" },
      { label: "std/uuid", slug: "docs/types/uuid" },
      { label: "@haus-fmt/money", slug: "docs/types/money" },
      { label: "@haus-fmt/geo", slug: "docs/types/geo" },
      { label: "@haus-fmt/net", slug: "docs/types/net" },
    ],
  },
  {
    label: "Tools",
    items: [
      { label: "Command line", slug: "docs/cli" },
      { label: "Editors", slug: "docs/editors" },
      { label: "Playground", link: "/play" },
      { label: "Format, compare, hash", link: "/tools" },
    ],
  },
  {
    label: "Languages",
    items: [
      { label: "Overview", slug: "docs/languages" },
      { label: "TypeScript", slug: "docs/languages/typescript" },
      { label: "Effect", slug: "docs/languages/effect" },
      { label: "Python", slug: "docs/languages/python" },
      { label: "Rust", slug: "docs/languages/rust" },
      { label: "Go", slug: "docs/languages/go" },
      { label: "Java and Kotlin", slug: "docs/languages/jvm" },
      { label: "Swift", slug: "docs/languages/swift" },
      { label: "Zig and C", slug: "docs/languages/zig" },
      { label: "Roc", slug: "docs/languages/roc" },
      { label: "Blood", slug: "docs/languages/blood" },
      { label: "Host types", slug: "docs/languages/host-types" },
    ],
  },
  {
    label: "About haus",
    items: [
      { label: "Design and FAQ", slug: "docs/design" },
      { label: "Why you can trust haus", slug: "docs/trust" },
      { label: "Performance", slug: "docs/performance" },
      { label: "Size and tokens", slug: "docs/size" },
      { label: "Benchmark details", slug: "docs/benchmarks" },
    ],
  },
  {
    label: "Reference",
    items: [
      { label: "Error codes", slug: "docs/errors" },
      { label: "Specification", slug: "docs/spec" },
      { label: "Spec: rules", slug: "docs/spec/rules" },
      { label: "Spec: packages", slug: "docs/spec/packages" },
      { label: "Spec: std/time", slug: "docs/spec/time" },
    ],
  },
];
