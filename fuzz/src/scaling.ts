/**
 * The scaling matrix (fuzz/README.md, "The scaling matrix"): hostile inputs
 * for schemas and rules, generated as reference construct × shape ×
 * operation. timing.ts --matrix runs every cell at doubling sizes on every
 * binding and fails a cell whose time or memory grows faster than its input.
 *
 * To add a construct, add its name to `CONSTRUCTS` and its cells to `CELLS`;
 * scaling.test.ts then asks for a cell, or a reason in `LEFT_OUT`, for every
 * shape and operation.
 *
 * An input is everything the binding reads: the schema and the data. A cell
 * that decodes grows both, so work of schema size × data size is quadratic
 * here, although it is linear in the data for each schema.
 */

/** What refers to something else, or, in the last two rows, is only data. */
export const CONSTRUCTS = ["alias", "spread", "generic", "import", "function", "pattern", "chars", "binder", "field", "attribute", "is", "clause", "literal", "comment"] as const
export type Construct = (typeof CONSTRUCTS)[number]

/**
 * - `chain`: each definition refers to the one before.
 * - `fan`: n definitions refer to the same one.
 * - `diamond`: each definition refers to the one before twice: 2^n paths.
 * - `wide`: one definition with n parts.
 * - `deep`: one definition written n levels deep.
 * - `dead`: something large that has no effect: nothing uses it, or what uses it doesn't need it. Its text and its cost
 *   pay for looking at it once, not again for each of something else (spec §14, "The work of loading").
 */
export const SHAPES = ["chain", "fan", "diamond", "wide", "deep", "dead"] as const
export type Shape = (typeof SHAPES)[number]

/**
 * - `schema-load`, `rule-load`: read a schema file without and with rules.
 * - `decode`: decode a value with a type that has no rule.
 * - `check`: decode a value or a string that a rule checks.
 * - `all-errors`: check a document, all errors and hints reported.
 * - `json`: decode and write schema-based JSON, or read self-describing JSON.
 * - `format`: the pretty layout. `hash`: build the value in code, hash it.
 * - `plain`, `declarations`: `parsePlain` and `schemaDeclarations`, which only TypeScript has.
 */
export const OPS = ["schema-load", "rule-load", "decode", "check", "all-errors", "json", "format", "hash", "plain", "declarations"] as const
export type Op = (typeof OPS)[number]

/** A directory of schema files, for the import cells. */
export interface Tree {
  readonly entry: string
  /** The entry first. The size of the input counts the text of 256 files, the most a schema may have, and every name. */
  readonly files: Readonly<Record<string, string>>
}

/** One input, for the operation of its cell. */
export interface Input {
  /** The schema file. */
  readonly schema?: string | undefined
  readonly tree?: Tree
  /** `data`'s type; `Root` if left out. */
  readonly type?: string
  /** haus text; JSON for `literal/…/json`, build instructions (README, "Values built in code") for `hash`. */
  readonly data?: string
  /** `data` is the string argument of a `closed < T String >`, not haus text (rules.md Appendix A, `TYPE HEX`). */
  readonly argument?: boolean
}

export interface Cell {
  readonly construct: Construct
  readonly shape: Shape
  readonly op: Op
  /** Tells the cells of one place of the matrix apart. */
  readonly variant?: string
  readonly about: string
  /** The first size, and the last one with and without --quick. */
  readonly sizes: readonly [from: number, quick: number, full: number]
  /** How the sizes grow; they double if left out. */
  readonly factor?: number
  readonly gen: (n: number) => Input
  /** What an input of size n may cost, where the spec allows more than its size; time is judged against this. */
  readonly cost?: (n: number) => number
  /** The right answers, if not `ok`: error codes, or `no` for a value the rule rejects. */
  readonly expect?: readonly string[]
  /** An input past a limit, or past the load budget of the design, may be refused: with one of `LIMITS`. */
  readonly refusable?: boolean
  /**
   * The most memory a run on size n may take, in MB, the runtime's own included: for work whose memory grows with the
   * input either way, where only the amount tells a leak from what the input needs.
   */
  readonly mostMb?: (n: number) => number
  /** The stack of the runner's main thread, in KiB, for the bindings that read on it (matrix-tools.ts, `OWN_STACK`). */
  readonly stackKb?: number
}

/** The codes of a clean refusal: a limit, never a mistake in the input (spec §17). */
export const LIMITS: ReadonlySet<string> = new Set([
  "type-too-deep", "rule-too-large", "schema-too-large", "growing-recursion", "nesting-too-deep", "text-too-long", "file-too-large", "too-many-files", "too-many-nodes", "number-too-long", "string-too-long", "value-too-long",
])

/** `construct/shape/op`, and the variant. */
export const cellId = (c: Pick<Cell, "construct" | "shape" | "op" | "variant">): string => [c.construct, c.shape, c.op, ...(c.variant ? [c.variant] : [])].join("/")

// ── Building blocks ─────────────────────────────────────────────────────

const rep = (n: number, f: (i: number) => string, sep = ""): string => Array.from({ length: n }, (_, i) => f(i)).join(sep)
/** `T_1 … T_n`, each line made from its number and the one before. */
const steps = (n: number, f: (i: number, before: number) => string): string => rep(n, (i) => f(i + 1, i))
const array = (n: number, item: (i: number) => string): string => `[${rep(n, item, ",")}]`
/** `n` characters, each run of its own in a set: every other ideograph. */
const run = (i: number): string => String.fromCodePoint(0x4e00 + 2 * i)
/**
 * The i-th number of an order that looks random and never repeats. A processor learns an order that repeats, up to some
 * length: small sizes would then be cheaper for each character than large ones, which looks like more than linear time.
 */
const scattered = (i: number): number => {
  const x = Math.imul(i ^ (i >>> 15), 0x2c1b3c6d)
  const y = Math.imul(x ^ (x >>> 12), 0x297a2d39)
  return (y ^ (y >>> 15)) >>> 0
}

/** `type T = closed < T String >` with its conditions on `s`, and examples no loader runs. */
const stringRule = (conditions: string, name = "T"): string =>
  `type ${name} = closed < ${name} String >\n  by "x"\n  where ${name}(s): ${conditions}\n  ok ${name}("a")\n  bad ${name}("b")\n`
/** The same for an `Int8` named `a`. */
const intRule = (conditions: string, name = "T"): string =>
  `type ${name} = closed < ${name} Int8 >\n  by "x"\n  where ${name}(a): ${conditions}\n  ok ${name}(0)\n  bad ${name}(1)\n`

/** Functions `f1 … fk` whose call `fk(a)` is 2^k − 1 nodes once its calls are replaced by their bodies. */
const doubling = (k: number): string => `fn f1(x) = x\n${rep(k - 1, (i) => `fn f${i + 2}(x) = f${i + 1}(x) + f${i + 1}(x)\n`)}`
/** Functions, the last one `h`, whose call `h(a)` is about n nodes: the sum of the `f_i` for the bits of n. */
const costly = (n: number): string => {
  const bits = Array.from({ length: Math.floor(Math.log2(n)) }, (_, i) => i + 1).filter((i) => (n >> i) & 1)
  return `${doubling(bits.at(-1)!)}fn h(x) = ${bits.map((i) => `f${i}(x)`).join(" + ")}\n`
}

/** Text of `a` and `b` that no cache of automaton states helps with. */
const ab = (n: number): string => {
  let s = ""
  for (let i = 0, x = 123456789; i < n; i++) {
    x = (Math.imul(x, 1103515245) + 12345) >>> 0
    s += (x >>> 16) & 1 ? "a" : "b"
  }
  return s
}
/** `c* "a" c*m`, m counted in parts of at most 255: unambiguous, with every position live on `ab`. */
const tail = (positions: number): string => {
  const m = positions - 2
  return `c* "a" ${rep(Math.floor(m / 255), () => "c*255", " ")} ${m % 255 ? `c*${m % 255}` : ""}`.trimEnd()
}
const AB = 'chars c = "a" | "b"\n'
/** `"a"*n`, counted in parts of at most 255. */
const counted = (n: number): string => rep(Math.ceil(n / 255), (i) => `"a"*${Math.min(255, n - 255 * i)}`, " ")
/** n instances of the generic type `G`, each with a type of its own. */
const instances = (n: number): string => rep(n, (i) => `type A${i} = G B${i}\ntype B${i} = Int\n`)

/** `open` and `close` around `inner`, n deep. */
const nested = (n: number, open: string, close: string, inner: string): string => open.repeat(n) + inner + close.repeat(n)

/**
 * A case of n arguments that n variants copy, each the type of a field, and a value that takes another case of each.
 * The `Secret` is for bindings that look for what holds one only in a schema with one.
 */
const copied = (n: number): Input => ({
  schema: `type V = < A ${rep(n, () => "Int", " ")} >\n${rep(n, (i) => `type W${i} = < ...V | Z >\n`)}type Root = { s?: Secret Int, ${rep(n, (i) => `w${i}: W${i}`, ", ")} }\n`,
  data: `{ ${rep(n, (i) => `w${i}: Z`, ", ")} }`,
})
/** The same for names: a tag and a key of 16·n characters each. */
const longNames = (n: number): Input => ({
  schema: `type V = < A${"a".repeat(16 * n)} >\ntype R = { k${"k".repeat(16 * n)}?: Int }\n${rep(n, (i) => `type W${i} = < ...V | Z { ...R } >\n`)}type Root = { s?: Secret Int, ${rep(n, (i) => `w${i}: W${i}`, ", ")} }\n`,
  data: `{ ${rep(n, (i) => `w${i}: Z {}`, ", ")} }`,
})

/** A record of n optional fields, and 64·n records without one of them. */
const sparse = (n: number): Input => ({ schema: `type R = { ${rep(n, (i) => `f${i}?: Int`, ", ")} }\ntype Root = Array R\n`, data: array(64 * n, () => "{}") })

/** An import tree whose entry file imports `./x` once per type of it. */
const sameFile = (n: number, pad: number): Record<string, string> => ({
  "entry.schema.haus": `${rep(n, (i) => `import ./x (T${i})\n`)}type Root = T0\n`,
  "x.schema.haus": `${rep(n, (i) => `type T${i} = Int\n`)}// ${"p".repeat(pad)}\n`,
})

// ── The cells ───────────────────────────────────────────────────────────

const DEEP = [1000, 64_000, 256_000] as const

export const CELLS: readonly Cell[] = [
  // ── alias
  {
    construct: "alias", shape: "chain", op: "schema-load", about: "A_i = A_(i-1), the first one first", sizes: [250, 8000, 32_000],
    gen: (n) => ({ schema: `type A0 = Int\n${steps(n, (i, b) => `type A${i} = A${b}\n`)}type Root = A${n}\n` }),
  },
  {
    construct: "alias", shape: "chain", op: "schema-load", variant: "root-first", about: "the same chain, the last one first", sizes: [250, 8000, 32_000],
    gen: (n) => ({ schema: `type Root = A${n}\n${rep(n, (i) => `type A${n - i} = A${n - i - 1}\n`)}type A0 = Int\n` }),
  },
  {
    construct: "alias", shape: "chain", op: "decode", about: "100·n values of a type n aliases away", sizes: [32, 1024, 2048],
    gen: (n) => ({ schema: `type A0 = Int8\n${steps(n, (i, b) => `type A${i} = A${b}\n`)}type Root = Array A${n}\n`, data: array(100 * n, () => "1") }),
  },
  {
    construct: "alias", shape: "chain", op: "json", about: "the same values written as JSON", sizes: [32, 1024, 2048],
    gen: (n) => ({ schema: `type A0 = Int8\n${steps(n, (i, b) => `type A${i} = A${b}\n`)}type Root = Array A${n}\n`, data: array(100 * n, () => "1") }),
  },
  { construct: "alias", shape: "fan", op: "schema-load", about: "n aliases of one type", sizes: [1000, 32_000, 40_000], gen: (n) => ({ schema: `type R = { x: Int }\n${rep(n, (i) => `type A${i} = R\n`)}` }) },
  { construct: "alias", shape: "deep", op: "schema-load", about: "an alias in n parentheses", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `type A = ${nested(n, "(", ")", "Int")}\n` }) },

  // ── spread
  {
    construct: "spread", shape: "chain", op: "schema-load", about: "R_i = { ...R_(i-1), f_i: Int }", sizes: [125, 4000, 16_000], refusable: true,
    gen: (n) => ({ schema: `type R0 = { f0: Int }\n${steps(n, (i, b) => `type R${i} = { ...R${b}, f${i}: Int }\n`)}` }),
  },
  {
    construct: "spread", shape: "chain", op: "schema-load", variant: "variant", about: "V_i = < ...V_(i-1) | T_i >", sizes: [125, 4000, 16_000], refusable: true,
    gen: (n) => ({ schema: `type V0 = < T0 >\n${steps(n, (i, b) => `type V${i} = < ...V${b} | T${i} >\n`)}` }),
  },
  {
    construct: "spread", shape: "fan", op: "schema-load", about: "n records spread one of n fields", sizes: [125, 4000, 16_000], refusable: true,
    gen: (n) => ({ schema: `type Big = { ${rep(n, (i) => `f${i}: Int`, ", ")} }\n${rep(n, (i) => `type A${i} = { ...Big, z${i}: Int }\n`)}` }),
  },
  {
    construct: "spread", shape: "fan", op: "schema-load", variant: "arguments", about: "n variants spread a case of n arguments, which each copy shares", sizes: [500, 16_000, 32_000], refusable: true,
    gen: (n) => ({ schema: copied(n).schema }),
  },
  {
    construct: "spread", shape: "fan", op: "schema-load", variant: "arguments-recursive", about: "the same, each variant also holding itself", sizes: [500, 16_000, 24_000], refusable: true,
    gen: (n) => ({ schema: `type V = < A ${rep(n, () => "Int", " ")} >\n${rep(n, (i) => `type W${i} = < ...V | S W${i} >\n`)}` }),
  },
  { construct: "spread", shape: "fan", op: "decode", variant: "arguments", about: "a value of each of those variants", sizes: [500, 8000, 16_000], refusable: true, gen: copied },
  { construct: "spread", shape: "fan", op: "all-errors", variant: "arguments", about: "the same value, checked", sizes: [500, 8000, 16_000], refusable: true, gen: copied },
  { construct: "spread", shape: "fan", op: "json", variant: "arguments", about: "the same value, written as JSON", sizes: [500, 8000, 16_000], refusable: true, gen: copied },
  { construct: "spread", shape: "fan", op: "schema-load", variant: "names", about: "n variants spread a tag and a key of 16·n characters, which each copy shares", sizes: [500, 8000, 11_000], refusable: true, gen: (n) => ({ schema: longNames(n).schema }) },
  { construct: "spread", shape: "fan", op: "decode", variant: "names", about: "a value of each of those variants", sizes: [500, 8000, 11_000], refusable: true, gen: longNames },
  { construct: "spread", shape: "fan", op: "all-errors", variant: "names", about: "the same value, checked", sizes: [500, 8000, 11_000], refusable: true, gen: longNames },
  { construct: "spread", shape: "fan", op: "json", variant: "names", about: "the same value, written as JSON", sizes: [500, 8000, 11_000], refusable: true, gen: longNames },
  {
    construct: "spread", shape: "diamond", op: "schema-load", about: "R_i = { a: { ...R_(i-1) }, b: { ...R_(i-1) } }", sizes: [4, 128, 128],
    gen: (n) => ({ schema: `type R0 = { x: Int }\n${steps(n, (i, b) => `type R${i} = { a: { ...R${b} }, b: { ...R${b} } }\n`)}type Root = R${n}\n` }),
  },
  {
    construct: "spread", shape: "diamond", op: "schema-load", variant: "variant", about: "V_i = < A < ...V_(i-1) > | B < ...V_(i-1) > >", sizes: [4, 128, 128],
    gen: (n) => ({ schema: `type V0 = < X >\n${steps(n, (i, b) => `type V${i} = < A < ...V${b} > | B < ...V${b} > >\n`)}type Root = V${n}\n` }),
  },
  {
    construct: "spread", shape: "diamond", op: "schema-load", variant: "shared", about: "n levels that each spread the one below n/2 times, one of them a level deeper; 2·n records spread the last", sizes: [16, 54, 122], factor: 1.5, refusable: true,
    // About n³/4 members are copied, which the load cost pays for.
    cost: (n) => n ** 3,
    gen: (n) => ({
      schema: `type S0 = { x: Int }\n${steps(n, (i, b) => `type S${i} = { b: { c: { ...S${b} } }, ${rep(n >> 1, (j) => `a${j}: { ...S${b} }`, ", ")} }\n`)}${rep(2 * n, (j) => `type T${j} = { ...S${n}, z${j}: Int }\n`)}`,
    }),
  },
  {
    construct: "spread", shape: "diamond", op: "declarations", about: "the TypeScript declarations of the diamond", sizes: [4, 128, 128],
    gen: (n) => ({ schema: `type R0 = { x: Int }\n${steps(n, (i, b) => `type R${i} = { a: { ...R${b} }, b: { ...R${b} } }\n`)}type Root = R${n}\n` }),
  },
  {
    construct: "spread", shape: "wide", op: "schema-load", about: "one record that spreads n others", sizes: [500, 16_000, 16_000],
    gen: (n) => ({ schema: `${rep(n, (i) => `type R${i} = { f${i}: Int }\n`)}type Root = { ${rep(n, (i) => `...R${i}`, ", ")} }\n` }),
  },
  { construct: "spread", shape: "deep", op: "schema-load", about: "n nested records, each with a spread", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `type R = { x: Int }\ntype Root = ${nested(n, "{ ...R, a: ", " }", "Int")}\n` }) },
  {
    construct: "spread", shape: "fan", op: "rule-load", variant: "warnings", about: "n types that spread the cases of a type with a rule: a warning each, 200 of them reported", sizes: [1000, 16_000, 24_000],
    gen: (n) => ({ schema: `${intRule("a >= 0")}${rep(n, (i) => `type S${i} = closed < ...T >\n`)}` }),
  },

  {
    construct: "spread", shape: "dead", op: "schema-load", about: "n spreads of a record without fields", sizes: [2000, 64_000, 128_000],
    gen: (n) => ({ schema: `type E = {}\ntype Root = { ${rep(n, () => "...E, ")}x: Int }\n` }),
  },
  {
    construct: "spread", shape: "dead", op: "schema-load", variant: "variant", about: "n spreads of a variant without cases", sizes: [2000, 64_000, 128_000],
    gen: (n) => ({ schema: `type E = < >\ntype Root = < ${rep(n, () => "...E | ")}X >\n` }),
  },
  {
    construct: "spread", shape: "dead", op: "schema-load", variant: "instances", about: "n spreads of a record without fields in a generic type with n instances", sizes: [500, 16_000, 20_000],
    gen: (n) => ({ schema: `type E = {}\ntype G a = { ${rep(n, () => "...E, ")}x: a }\n${instances(n)}` }),
  },
  {
    construct: "spread", shape: "dead", op: "schema-load", variant: "variant-instances", about: "the same with a variant without cases", sizes: [500, 16_000, 20_000],
    gen: (n) => ({ schema: `type E = < >\ntype G a = < ${rep(n, () => "...E | ")}X a >\n${instances(n)}` }),
  },

  // ── generic
  {
    construct: "generic", shape: "dead", op: "schema-load", about: "a generic type of n fields that nothing uses", sizes: [1000, 32_000, 64_000],
    gen: (n) => ({ schema: `type G a = { ${rep(n, (i) => `f${i}: a`, ", ")} }\ntype Root = Int\n` }),
  },
  {
    construct: "generic", shape: "dead", op: "schema-load", variant: "parameters", about: "n parameters that nothing uses", sizes: [1000, 32_000, 128_000],
    gen: (n) => ({ schema: `type G ${rep(n, (i) => `p${i}`, " ")} = Int\ntype Root = Int\n` }),
  },
  {
    construct: "generic", shape: "dead", op: "schema-load", variant: "cases", about: "the same, each in a case of its own", sizes: [1000, 32_000, 40_000],
    gen: (n) => ({ schema: `type G ${rep(n, (i) => `p${i}`, " ")} = < ${rep(n, (i) => `C${i} p${i}`, " | ")} >\ntype Root = Int\n` }),
  },
  {
    construct: "generic", shape: "dead", op: "schema-load", variant: "name", about: "n instances of a type whose name has 16·n characters", sizes: [500, 14_000, 14_000],
    gen: (n) => ({ schema: `type N${"n".repeat(16 * n)} a = Int\ntype G a = { x: N${"n".repeat(16 * n)} a }\n${instances(n)}` }),
  },
  {
    construct: "generic", shape: "chain", op: "schema-load", about: "G_i a = G_(i-1) a", sizes: [250, 4000, 4000],
    gen: (n) => ({ schema: `type G0 a = { x: a }\n${steps(n, (i, b) => `type G${i} a = G${b} a\n`)}type Root = G${n} Int\n` }),
  },
  {
    construct: "generic", shape: "chain", op: "schema-load", variant: "wrapped", about: "F_i a = F_(i-1) (Array … a), a hundred deep", sizes: [8, 512, 512], refusable: true,
    gen: (n) => ({ schema: `type F0 a = ${nested(100, "(Array ", ")", "a")}\n${steps(n, (i, b) => `type F${i} a = F${b} ${nested(100, "(Array ", ")", "a")}\n`)}type Root = F${n} Int\n` }),
  },
  {
    construct: "generic", shape: "chain", op: "decode", about: "100·n values of a type n generic definitions away", sizes: [32, 1024, 2048],
    gen: (n) => ({ schema: `type G0 a = a\n${steps(n, (i, b) => `type G${i} a = G${b} a\n`)}type Root = Array (G${n} Int8)\n`, data: array(100 * n, () => "1") }),
  },
  {
    construct: "generic", shape: "diamond", op: "schema-load", about: "F_i a = F_(i-1) (P a a): 2·n instances", sizes: [16, 256, 2048],
    gen: (n) => ({ schema: `type P a b = { l: a, r: b }\ntype F0 a = P a a\n${steps(n, (i, b) => `type F${i} a = F${b} (P a a)\n`)}type Root = F${n} Int\n` }),
  },
  {
    construct: "generic", shape: "diamond", op: "schema-load", variant: "permuted", about: "one definition of n parameters that swaps and rotates them: n! instances", sizes: [2, 16, 32], refusable: true,
    gen: (n) => {
      const ps = Array.from({ length: n }, (_, i) => `p${i}`)
      return {
        schema: `type G ${ps.join(" ")} = { x: p0, s: Maybe (G ${[ps[1], ps[0], ...ps.slice(2)].join(" ")}), r: Maybe (G ${[...ps.slice(1), ps[0]].join(" ")}) }\n${rep(n, (i) => `type T${i} = < X${i} >\n`)}type Root = G ${rep(n, (i) => `T${i}`, " ")}\n`,
      }
    },
  },
  {
    construct: "generic", shape: "diamond", op: "all-errors", about: "a wrong value where n levels of P a a are expected: a message may name the type", sizes: [4, 64, 64], expect: ["error"],
    gen: (n) => ({ schema: `type P a b = { l: a, r: b }\ntype F0 a = P a a\n${steps(n, (i, b) => `type F${i} a = F${b} (P a a)\n`)}type Root = F${n} Int\n`, data: "{ l: 1, r: 1 }" }),
  },
  {
    construct: "generic", shape: "fan", op: "schema-load", about: "a body of n fields at n arguments", sizes: [125, 4000, 8000], refusable: true,
    gen: (n) => ({ schema: `type G a = { ${rep(n, (i) => `f${i}: a`, ", ")} }\n${rep(n, (i) => `type T${i} = < X${i} >\n`)}type Root = { ${rep(n, (i) => `u${i}: G T${i}`, ", ")} }\n` }),
  },
  {
    construct: "generic", shape: "fan", op: "schema-load", variant: "arguments", about: "n instances that each spread a case of n arguments", sizes: [500, 16_000, 24_000], refusable: true,
    gen: (n) => ({ schema: `type V = < A ${rep(n, () => "Int", " ")} >\ntype G a = < ...V | B a >\n${rep(n, (i) => `type W${i} = G { x: Int }\n`)}` }),
  },
  {
    construct: "generic", shape: "wide", op: "schema-load", about: "one record with n instances of a small type", sizes: [500, 8000, 8000], refusable: true,
    gen: (n) => ({ schema: `type G a = { x: a }\n${rep(n, (i) => `type T${i} = < X${i} >\n`)}type Root = { ${rep(n, (i) => `u${i}: G T${i}`, ", ")} }\n` }),
  },
  { construct: "generic", shape: "deep", op: "schema-load", about: "Maybe (Maybe (…)), n deep", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `type R = ${nested(n, "Maybe (", ")", "Int")}\n` }) },

  // ── import
  {
    construct: "import", shape: "chain", op: "schema-load", about: "n files, each importing the next", sizes: [16, 512, 1024], refusable: true,
    gen: (n) => ({ tree: { entry: "f0.schema.haus", files: Object.fromEntries(Array.from({ length: n }, (_, i) => [`f${i}.schema.haus`, i + 1 < n ? `import ./f${i + 1} (T${i + 1})\ntype T${i} = { x: T${i + 1} }\n` : `type T${i} = { x: Int }\n`])) } }),
  },
  {
    // 256 files are the most a schema may have. 1 MiB is what the main thread has on Windows.
    construct: "import", shape: "chain", op: "schema-load", variant: "small-stack", about: "n files, each importing the next, on a stack of 1 MiB", sizes: [125, 250, 250], stackKb: 1024,
    gen: (n) => ({ tree: { entry: "f0.schema.haus", files: Object.fromEntries(Array.from({ length: n }, (_, i) => [`f${i}.schema.haus`, i + 1 < n ? `import ./f${i + 1} (T${i + 1})\ntype T${i} = { x: T${i + 1} }\n` : `type T${i} = { x: Int }\n`])) } }),
  },
  {
    construct: "import", shape: "fan", op: "schema-load", about: "n files that each import 32·n types of one file", sizes: [8, 64, 128],
    gen: (n) => {
      const names = rep(32 * n, (i) => `B${i}`, ", ")
      return {
        tree: {
          entry: "entry.schema.haus",
          files: {
            "entry.schema.haus": `${rep(n, (i) => `import ./f${i} (T${i})\n`)}type Root = { ${rep(n, (i) => `u${i}: T${i}`, ", ")} }\n`,
            "big.schema.haus": rep(32 * n, (i) => `type B${i} = { x: Int }\n`),
            ...Object.fromEntries(Array.from({ length: n }, (_, i) => [`f${i}.schema.haus`, `import ./big (${names})\ntype T${i} = { x: B0 }\n`])),
          },
        },
      }
    },
  },
  {
    construct: "import", shape: "diamond", op: "schema-load", about: "n layers of two files that import both of the next: 2^n paths", sizes: [4, 64, 64],
    gen: (n) => ({
      tree: {
        entry: "a0.schema.haus",
        files: Object.fromEntries(
          Array.from({ length: n }, (_, i) => i).flatMap((i) =>
            ["a", "b"].map((s) => {
              const name = `${s.toUpperCase()}${i}`, next = i + 1
              return [`${s}${i}.schema.haus`, next < n ? `import ./a${next} (A${next})\nimport ./b${next} (B${next})\ntype ${name} = { x: A${next}, y: B${next} }\n` : `type ${name} = { x: Int }\n`]
            }),
          ),
        ),
      },
    }),
  },
  {
    construct: "import", shape: "wide", op: "schema-load", variant: "same-file", about: "n imports of one file of 256·n bytes", sizes: [125, 4000, 4000],
    gen: (n) => ({ tree: { entry: "entry.schema.haus", files: sameFile(n, 240 * n) } }),
  },
  {
    construct: "import", shape: "wide", op: "schema-load", variant: "directory", about: "n imports from a directory of n other files", sizes: [125, 2000, 8000],
    gen: (n) => ({ tree: { entry: "entry.schema.haus", files: { ...sameFile(n, 0), ...Object.fromEntries(Array.from({ length: n }, (_, i) => [`other${i}.txt`, ""])) } } }),
  },
  {
    construct: "import", shape: "wide", op: "schema-load", variant: "files", about: "imports of n files of 64 KiB, of which only 256 may be read", sizes: [300, 1200, 4800], refusable: true,
    gen: (n) => ({
      tree: {
        entry: "entry.schema.haus",
        files: {
          "entry.schema.haus": `${rep(n, (i) => `import ./f${i} (T${i})\n`)}type Root = T0\n`,
          ...Object.fromEntries(Array.from({ length: n }, (_, i) => [`f${i}.schema.haus`, `type T${i} = Int\n// ${"p".repeat(1 << 16)}\n`])),
        },
      },
    }),
  },

  {
    construct: "import", shape: "dead", op: "schema-load", about: "n types imported from one file, none of them used", sizes: [1000, 32_000, 48_000],
    gen: (n) => ({ tree: { entry: "entry.schema.haus", files: { "entry.schema.haus": `import ./x (${rep(n, (i) => `T${i}`, ", ")})\ntype Root = Int\n`, "x.schema.haus": rep(n, (i) => `type T${i} = Int\n`) } } }),
  },

  // ── function
  {
    construct: "function", shape: "dead", op: "rule-load", about: "a sum of n terms for a parameter that isn't used", sizes: [2000, 64_000, 200_000],
    gen: (n) => ({ schema: `fn f(x) = 1\n${stringRule(`f(len(s)${" + 1".repeat(n)}) == 1`)}` }),
  },
  {
    construct: "function", shape: "dead", op: "rule-load", variant: "calls", about: "n distinct calls there, of a function whose name has 16·n characters", sizes: [500, 16_000, 24_000],
    gen: (n) => ({ schema: `fn g${"g".repeat(16 * n)}(x) = x\nfn h(x) = g${"g".repeat(16 * n)}(x)\nfn f(x) = 1\n${stringRule(`f(${rep(n, (i) => `h(${i})`, " + ")}) == 1`)}` }),
  },
  {
    construct: "function", shape: "dead", op: "rule-load", variant: "definition", about: "a function of n terms that nothing calls", sizes: [2000, 64_000, 200_000], expect: ["rule-invalid"],
    gen: (n) => ({ schema: `fn f(x) = x${" + 1".repeat(n)}\ntype Root = Int\n` }),
  },
  {
    construct: "function", shape: "chain", op: "rule-load", about: "f_i(x) = f_(i-1)(x) + 1", sizes: [125, 8000, 32_000], refusable: true,
    gen: (n) => ({ schema: `fn f0(x) = x\n${steps(n, (i, b) => `fn f${i}(x) = f${b}(x) + 1\n`)}${stringRule(`f${n}(len(s)) >= 0`)}` }),
  },
  {
    construct: "function", shape: "fan", op: "rule-load", about: "n clauses call a function of about n nodes", sizes: [125, 4000, 4000], refusable: true,
    gen: (n) => ({
      schema: `${costly(n)}type T = closed < ${rep(n, (i) => `C${i} Int8`, " | ")} >\n  by "x"\n${rep(n, (i) => `  where C${i}(a): h(a) >= -600000\n`)}  ok C0(0)\n  bad C0(1)\n`,
    }),
  },
  { construct: "function", shape: "diamond", op: "rule-load", about: "f_i(x) = f_(i-1)(x) + f_(i-1)(x); past 38 of them the sum may leave 64 bits", sizes: [8, 2048, 16_384], expect: ["ok", "rule-invalid"], refusable: true, gen: (n) => ({ schema: `${doubling(n)}${stringRule(`f${n}(len(s)) == 1`)}` }) },
  {
    construct: "function", shape: "diamond", op: "check", about: "64·n values under a condition of about n nodes", sizes: [125, 4000, 4000], refusable: true,
    gen: (n) => ({ schema: `${costly(n)}${intRule("h(a) >= -600000")}type Root = Array T\n`, data: array(64 * n, () => "T(1)") }),
  },
  {
    construct: "function", shape: "wide", op: "rule-load", about: "a function of n parameters", sizes: [1000, 32_000, 64_000], refusable: true,
    gen: (n) => ({ schema: `fn f(${rep(n, (i) => `a${i}`, ", ")}) = a0\n${stringRule(`f(${rep(n, () => "1", ", ")}) == 1`)}` }),
  },
  { construct: "function", shape: "deep", op: "rule-load", about: "f(f(…)), n deep", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `fn f(x) = x\n${stringRule(`${nested(n, "f(", ")", "1")} == 1`)}` }) },

  // ── pattern
  {
    construct: "pattern", shape: "chain", op: "rule-load", about: "p_i = p_(i-1)", sizes: [125, 8000, 32_000], refusable: true,
    gen: (n) => ({ schema: `pattern p0 = "a"\n${steps(n, (i, b) => `pattern p${i} = p${b}\n`)}${stringRule(`s is p${n}`)}` }),
  },
  {
    construct: "pattern", shape: "fan", op: "rule-load", about: "n types use one pattern of 64 positions", sizes: [125, 4000, 8000], refusable: true,
    gen: (n) => ({ schema: `${AB}pattern p = ${tail(64)}\n${rep(n, (i) => stringRule("s is p", `T${i}`))}` }),
  },
  { construct: "pattern", shape: "diamond", op: "rule-load", about: "p_i = p_(i-1) p_(i-1)", sizes: [8, 2048, 16_384], refusable: true, gen: (n) => ({ schema: `pattern p0 = "a"\n${steps(n, (i, b) => `pattern p${i} = p${b} p${b}\n`)}${stringRule(`s is p${n}`)}` }) },
  { construct: "pattern", shape: "wide", op: "rule-load", about: "one alternation of n patterns", sizes: [125, 8000, 16_000], refusable: true, gen: (n) => ({ schema: `${rep(n, (i) => `pattern p${i} = "${run(i)}"\n`)}${stringRule(`s is ${rep(n, (i) => `p${i}`, " | ")}`)}` }) },
  { construct: "pattern", shape: "deep", op: "rule-load", about: "a pattern in n parentheses", sizes: DEEP, refusable: true, gen: (n) => ({ schema: stringRule(`s is ${nested(n, "(", ")", '"a"')}`) }) },
  {
    construct: "pattern", shape: "fan", op: "rule-load", variant: "messages", about: "n types use a pattern of n conditions, each with a message of 512 characters", sizes: [32, 512, 1024], refusable: true,
    gen: (n) => ({ schema: `pattern p = {x: "a"*} where ${rep(n, (i) => `len(x) >= 0 otherwise "${String(i).padStart(512, "m")}"`, ", ")}\n${rep(n, (i) => stringRule("s is p", `T${i}`))}` }),
  },
  {
    construct: "pattern", shape: "wide", op: "rule-load", variant: "captures", about: "a pattern of n captures and n conditions that read none", sizes: [16, 4096, 16_384], refusable: true,
    gen: (n) => ({ schema: `pattern p = ${rep(n, (i) => `{x${i}: "a"}`, " ")} where ${rep(n, () => "1 < 2", ", ")}\n${stringRule("s is p")}` }),
  },
  {
    construct: "pattern", shape: "deep", op: "rule-load", variant: "quotes", about: 'n parentheses after `""""`, which is two strings: a reader that takes `"""` for a block string doesn\'t see them', sizes: DEEP, refusable: true,
    gen: (n) => ({ schema: `pattern p = """"\ntype R = ${nested(n, "(", ")", "Int")}\n` }),
  },

  {
    construct: "pattern", shape: "dead", op: "rule-load", about: "a literal of n characters, repeated no times", sizes: [64, 4096, 1_000_000], refusable: true, cost: (n) => n * n,
    gen: (n) => ({ schema: stringRule(`s is ("${"b".repeat(n)}")*0 "a"`) }),
  },
  {
    construct: "pattern", shape: "dead", op: "rule-load", variant: "count", about: "a count of n in a part repeated no times", sizes: [256, 4096, 1 << 28], factor: 4, refusable: true, cost: (n) => n * n,
    gen: (n) => ({ schema: stringRule(`s is ("a"*0..${n})*0 "a"`) }),
  },
  {
    construct: "pattern", shape: "dead", op: "rule-load", variant: "uses", about: "n parts of 1020 characters, each repeated no times", sizes: [125, 4000, 64_000], expect: ["schema-too-large"],
    gen: (n) => ({ schema: `pattern big = ${counted(1020)}\n${stringRule(`s is "a" ${rep(n, () => "big*0", " ")}`)}` }),
  },
  {
    construct: "pattern", shape: "dead", op: "rule-load", variant: "alternative", about: "an alternative of two literals of n characters, repeated no times", sizes: [64, 1024, 1024], refusable: true, cost: (n) => n * n,
    gen: (n) => ({ schema: stringRule(`s is ("${"b".repeat(n)}" | "${"c".repeat(n)}")*0 "a"`) }),
  },
  {
    construct: "pattern", shape: "dead", op: "rule-load", variant: "definitions", about: "n named patterns that nothing uses", sizes: [500, 16_000, 32_000],
    gen: (n) => ({ schema: `${rep(n, (i) => `pattern p${i} = "a"\n`)}type Root = Int\n` }),
  },
  {
    construct: "pattern", shape: "dead", op: "rule-load", variant: "integers", about: "120 integer captures around each other and n digits: too many of them, found once", sizes: [2000, 64_000, 200_000], refusable: true,
    gen: (n) => ({ schema: stringRule(`s is ${rep(120, (i) => `{c${i}: `)}${rep(n, () => '"1"', " ")}${" in 0..9}".repeat(120)}`) }),
  },

  // ── chars
  {
    construct: "chars", shape: "dead", op: "rule-load", about: "a set of n characters that nothing uses", sizes: [500, 16_000, 20_000],
    gen: (n) => ({ schema: `chars c = ${rep(n, (i) => `"${run(i)}"`, " | ")}\ntype Root = Int\n` }),
  },
  {
    construct: "chars", shape: "chain", op: "rule-load", about: "c_i = c_(i-1) and one character more", sizes: [125, 4000, 4000], refusable: true,
    gen: (n) => ({ schema: `chars c0 = "a"\n${steps(n, (i, b) => `chars c${i} = c${b} | "${run(i)}"\n`)}${stringRule(`s is c${n}*`)}` }),
  },
  {
    construct: "chars", shape: "fan", op: "rule-load", about: "n sets that add a character to one of n runs", sizes: [125, 4000, 4000], refusable: true,
    gen: (n) => ({ schema: `chars c = ${rep(n, (i) => `"${run(i)}"`, " | ")}\n${rep(n, (i) => `chars d${i} = c | "a"\n`)}${stringRule("s is c*")}` }),
  },
  { construct: "chars", shape: "diamond", op: "rule-load", about: "c_i = c_(i-1) | c_(i-1)", sizes: [8, 2048, 16_384], refusable: true, gen: (n) => ({ schema: `chars c0 = "a"\n${steps(n, (i, b) => `chars c${i} = c${b} | c${b}\n`)}${stringRule(`s is c${n}*`)}` }) },
  {
    construct: "chars", shape: "wide", op: "rule-load", about: "a set of n runs, listed n times in another", sizes: [125, 8000, 32_000], refusable: true,
    gen: (n) => ({ schema: `chars c = ${rep(n, (i) => `"${run(i % 20_000)}"`, " | ")}\nchars d = ${rep(n, () => "c", " | ")}\n${stringRule("s is d*")}` }),
  },
  {
    construct: "chars", shape: "wide", op: "check", about: "256·n characters against a set of n runs", sizes: [125, 4000, 4000], refusable: true,
    gen: (n) => ({ schema: `chars c = ${rep(n, (i) => `"${run(i)}"`, " | ")}\n${stringRule("s is c*")}`, type: "T", argument: true, data: rep(256 * n, (i) => run(scattered(i) % n)) }),
  },

  // ── binder
  {
    construct: "binder", shape: "chain", op: "rule-load", about: "a binder through n types: Top(T_n(…T_0(x)))", sizes: [16, 2048, 16_384], expect: ["ok", "schema-syntax"], refusable: true,
    // From 256 levels the examples are too deep for haus values: `schema-syntax`.
    gen: (n) => {
      const wrap = (inner: string) => `${rep(n, (i) => `T${n - i}(`)}T0(${inner})${")".repeat(n)}`
      return { schema: `type T0 = closed < T0 Int8 >\n${steps(n, (i, b) => `type T${i} = closed < T${i} T${b} >\n`)}type Top = closed < Top T${n} >\n  by "x"\n  where Top(${wrap("x")}): x >= 0\n  ok Top(${wrap("1")})\n  bad Top(${wrap("-1")})\n` }
    },
  },
  {
    construct: "binder", shape: "chain", op: "check", about: "one string that the clauses of n nested types read", sizes: [8, 64, 64], refusable: true,
    // Each of the n types reads the 32,768·n characters, up to the 64 steps a character that a schema may take.
    cost: (n) => n * n,
    gen: (n) => {
      const wrap = (k: number, inner: string) => `${rep(k, (i) => `T${k - i}(`)}T0(${inner})${")".repeat(k)}`
      const rule = (i: number) => `  by "x"\n  where ${wrap(i, "s")}: s is c*\n  ok ${wrap(i, '"a"')}\n  bad ${wrap(i, '"x"')}\n`
      return { schema: `${AB}type T0 = closed < T0 String >\n${rule(0)}${steps(n, (i, b) => `type T${i} = closed < T${i} T${b} >\n${rule(i)}`)}type Root = T${n}\n`, data: wrap(n, `"${ab(32_768 * n)}"`) }
    },
  },
  {
    construct: "binder", shape: "fan", op: "rule-load", about: "n types whose binders reach into one", sizes: [125, 4000, 8000],
    gen: (n) => ({ schema: `type U = closed < U Int8 >\n${rep(n, (i) => `type T${i} = closed < T${i} U >\n  by "x"\n  where T${i}(U(a)): a >= 0\n  ok T${i}(U(0))\n  bad T${i}(U(-1))\n`)}` }),
  },
  {
    construct: "binder", shape: "wide", op: "rule-load", about: "a binder of n names", sizes: [1000, 32_000, 64_000], refusable: true,
    gen: (n) => ({ schema: `type T = closed < T ${rep(n, () => "Int8", " ")} >\n  by "x"\n  where T(${rep(n, (i) => `a${i}`, ", ")}): a0 >= 0\n  ok T(${rep(n, () => "0", ", ")})\n  bad T(${rep(n, () => "-1", ", ")})\n` }),
  },
  {
    construct: "binder", shape: "deep", op: "rule-load", about: "A(A(…)), n deep", sizes: DEEP, expect: ["rule-invalid"], refusable: true,
    gen: (n) => ({ schema: `type A = closed < A A >\n  by "x"\n  where ${nested(n, "A(", ")", "_")}: 1 == 1\n  ok A(A)\n  bad A\n` }),
  },
  {
    construct: "binder", shape: "wide", op: "rule-load", variant: "conditions", about: "a binder of n names and n conditions that read none", sizes: [250, 16_000, 32_000], refusable: true,
    gen: (n) => ({ schema: `type T = closed < T ${rep(n, () => "Int8", " ")} >\n  by "x"\n  where T(${rep(n, (i) => `a${i}`, ", ")}): ${rep(n, () => "1 < 2", ", ")}\n  ok T(${rep(n, () => "0", ", ")})\n  bad T(${rep(n, () => "-1", ", ")})\n` }),
  },
  {
    construct: "binder", shape: "chain", op: "check", variant: "unread", about: "one string that the clauses of n nested types name and don't read", sizes: [8, 64, 64], refusable: true,
    gen: (n) => {
      const wrap = (k: number, inner: string) => `${rep(k, (i) => `T${k - i}(`)}T0(${inner})${")".repeat(k)}`
      const rule = (i: number) => `  by "x"\n  where ${wrap(i, "s")}: 1 < 2\n  ok ${wrap(i, '"a"')}\n  bad ${wrap(i, '"x"')}\n`
      return { schema: `type T0 = closed < T0 String >\n${rule(0)}${steps(n, (i, b) => `type T${i} = closed < T${i} T${b} >\n${rule(i)}`)}type Root = T${n}\n`, data: wrap(n, `"${ab(65_536 * n)}"`) }
    },
  },

  // ── field
  { construct: "field", shape: "chain", op: "schema-load", about: "N_i = { x: N_(i+1) }", sizes: [250, 16_000, 32_000], gen: (n) => ({ schema: `${rep(n, (i) => `type N${i} = { x: N${i + 1} }\n`)}type N${n} = Int\n` }) },
  { construct: "field", shape: "chain", op: "schema-load", variant: "bottom-up", about: "N_i = { x: N_(i-1) }", sizes: [250, 16_000, 32_000], gen: (n) => ({ schema: `type N0 = Int\n${steps(n, (i, b) => `type N${i} = { x: N${b} }\n`)}` }) },
  { construct: "field", shape: "chain", op: "schema-load", variant: "cycle", about: "N_i = { x: Maybe N_(i+1) }, the last one back to the first", sizes: [250, 16_000, 24_000], gen: (n) => ({ schema: rep(n, (i) => `type N${i} = { x: Maybe N${(i + 1) % n} }\n`) }) },
  { construct: "field", shape: "fan", op: "schema-load", about: "n records with a field of the same type", sizes: [1000, 32_000, 40_000], gen: (n) => ({ schema: rep(n, (i) => `type T${i} = { a: Int }\n`) }) },
  { construct: "field", shape: "fan", op: "schema-load", variant: "uninhabited", about: "n records that hold themselves: a warning each, 200 of them reported", sizes: [1000, 32_000, 36_000], gen: (n) => ({ schema: rep(n, (i) => `type T${i} = { a: T${i} }\n`) }) },
  { construct: "field", shape: "diamond", op: "schema-load", about: "D_i = { l: D_(i-1), r: D_(i-1) }", sizes: [250, 16_000, 24_000], gen: (n) => ({ schema: `type D0 = Int\n${steps(n, (i, b) => `type D${i} = { l: D${b}, r: D${b} }\n`)}` }) },
  { construct: "field", shape: "wide", op: "schema-load", about: "a record of n fields", sizes: [1125, 36_000, 72_000], gen: (n) => ({ schema: `type R = { ${rep(n, (i) => `f${i}: Int`, ", ")} }\n` }) },
  { construct: "field", shape: "wide", op: "schema-load", variant: "variant", about: "a variant of n tags", sizes: [1125, 36_000, 72_000], gen: (n) => ({ schema: `type V = < ${rep(n, (i) => `T${i}`, " | ")} >\n` }) },
  { construct: "field", shape: "wide", op: "schema-load", variant: "no-json-form", about: "a variant of n tags without a JSON form, on one line: a warning each, 200 of them reported", sizes: [1000, 32_000, 40_000], gen: (n) => ({ schema: `type V = < ${rep(n, (i) => `T${i} { _tag: Int }`, " | ")} >\n` }) },
  { construct: "field", shape: "wide", op: "decode", about: "64·n records without any of the type's n optional fields", sizes: [32, 4096, 8192], gen: sparse },
  { construct: "field", shape: "wide", op: "decode", variant: "variant", about: "each of a variant's n tags, eight times", sizes: [500, 16_000, 64_000], gen: (n) => ({ schema: `type V = < ${rep(n, (i) => `T${i}`, " | ")} >\ntype Root = Array V\n`, data: array(8 * n, (i) => `T${i % n}`) }) },
  { construct: "field", shape: "wide", op: "all-errors", about: "the same records, checked", sizes: [32, 4096, 8192], gen: sparse },
  { construct: "field", shape: "wide", op: "all-errors", variant: "unknown", about: "a record with n fields that a type of n others doesn't have: a hint each, 200 of them reported, and \"did you mean\" only for those", sizes: [500, 16_000, 32_000], gen: (n) => ({ schema: `type Root = { ${rep(n, (i) => `f${i}?: Int`, ", ")} }\n`, data: `{ ${rep(n, (i) => `g${i}: 1`, ", ")} }` }) },
  { construct: "field", shape: "wide", op: "json", about: "the same records, written as JSON", sizes: [32, 4096, 8192], gen: sparse },
  { construct: "field", shape: "wide", op: "format", about: "a record of n fields", sizes: [4000, 128_000, 512_000], gen: (n) => ({ data: `{ ${rep(n, (i) => `f${i}: ${i}`, ", ")} }` }) },
  { construct: "field", shape: "wide", op: "hash", about: "a record of n fields, in falling order", sizes: [4000, 128_000, 512_000], gen: (n) => ({ data: `r:${n} ${rep(n, (i) => `k:${Buffer.from(`f${String(n - i).padStart(7, "0")}`).toString("hex")} n:31`, " ")}` }) },
  { construct: "field", shape: "wide", op: "plain", about: "an array of n different tags", sizes: [500, 16_000, 64_000], gen: (n) => ({ data: array(n, (i) => `T${i}`) }) },
  { construct: "field", shape: "deep", op: "schema-load", about: "n nested records", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `type R = ${nested(n, "{ a: ", " }", "Int")}\n` }) },
  { construct: "field", shape: "deep", op: "schema-load", variant: "variant", about: "n nested variants", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `type V = ${nested(n, "< A ", " >", "Int")}\n` }) },
  { construct: "field", shape: "deep", op: "decode", about: "n lists that nest 200 deep", sizes: [125, 1000, 4000], gen: (n) => ({ schema: "type L = { n?: L }\ntype Root = Array L\n", data: array(n, () => nested(200, "{n:", "}", "{}")) }) },
  { construct: "field", shape: "deep", op: "json", about: "the same lists, written as JSON", sizes: [125, 1000, 4000], gen: (n) => ({ schema: "type L = { n?: L }\ntype Root = Array L\n", data: array(n, () => nested(200, "{n:", "}", "{}")) }) },
  { construct: "field", shape: "deep", op: "format", about: "n numbers inside 256 arrays: each on a line of its own, 512 columns in; formatted, they pass the text limit", sizes: [8000, 128_000, 1_024_000], refusable: true, gen: (n) => ({ data: nested(255, "[", "]", array(n, () => "1")) }) },
  { construct: "field", shape: "deep", op: "hash", about: "n values nested 200 deep", sizes: [125, 1000, 4000], gen: (n) => ({ data: `a:${n} ${rep(n, () => `${"a:1 ".repeat(200)}n:31`, " ")}` }) },

  // ── attribute
  { construct: "attribute", shape: "fan", op: "schema-load", about: "n uses of a deprecated type", sizes: [500, 16_000, 32_000], gen: (n) => ({ schema: `@deprecated type D = Int\ntype R = { ${rep(n, (i) => `f${i}: D`, ", ")} }\n` }) },
  { construct: "attribute", shape: "wide", op: "schema-load", about: "n fields with an unknown attribute", sizes: [500, 16_000, 32_000], gen: (n) => ({ schema: `type R = {\n${rep(n, (i) => `  @since("1") f${i}: Int,\n`)}}\n` }) },
  { construct: "attribute", shape: "wide", op: "schema-load", variant: "argument", about: "an attribute with an array of n numbers", sizes: [4000, 128_000, 256_000], gen: (n) => ({ schema: `@foo(${array(n, () => "1")})\ntype R = Int\n` }) },
  { construct: "attribute", shape: "wide", op: "all-errors", about: "a value with n deprecated fields", sizes: [500, 16_000, 32_000], gen: (n) => ({ schema: `type Root = { ${rep(n, (i) => `@deprecated f${i}: Int`, ", ")} }\n`, data: `{ ${rep(n, (i) => `f${i}: 1`, ", ")} }` }) },
  { construct: "attribute", shape: "deep", op: "schema-load", about: "an attribute with n nested arrays", sizes: DEEP, refusable: true, gen: (n) => ({ schema: `@foo(${nested(n, "[", "]", "")})\ntype R = Int\n` }) },

  // ── is
  { construct: "is", shape: "fan", op: "rule-load", about: "n conditions on one string", sizes: [16, 4096, 32_768], refusable: true, gen: (n) => ({ schema: stringRule(rep(n, () => 's is "a"*', ", ")) }) },
  { construct: "is", shape: "fan", op: "check", about: "n conditions with 64 live positions each on one string of 64·n characters", sizes: [16, 256, 256], refusable: true, gen: (n) => ({ schema: AB + stringRule(rep(n, () => `s is ${tail(64)}`, ", ")), type: "T", argument: true, data: matching(64 * n, 63) }) },
  { construct: "is", shape: "fan", op: "check", variant: "captures", about: "the same, each with a capture", sizes: [16, 256, 256], refusable: true, gen: (n) => ({ schema: AB + stringRule(rep(n, (i) => `s is {x${i}: c*} "a" c*62`, ", ")), type: "T", argument: true, data: matching(64 * n, 63) }) },
  { construct: "is", shape: "wide", op: "rule-load", about: "a pattern of n positions, all live: the load cost of rules.md §7.8 is n²", sizes: [64, 4096, 8192], refusable: true, cost: (n) => n * n, gen: (n) => ({ schema: AB + stringRule(`s is ${tail(n)}`) }) },
  { construct: "is", shape: "wide", op: "check", about: "a pattern with n live positions on 256·n characters", sizes: [64, 1024, 1024], refusable: true, gen: (n) => ({ schema: AB + stringRule(`s is ${tail(n)}`), type: "T", argument: true, data: matching(256 * n, n - 1) }) },
  { construct: "is", shape: "fan", op: "rule-load", variant: "lengths", about: "n conditions on one string and n on its length, which each `is` looks at first", sizes: [16, 4096, 16_384], refusable: true, gen: (n) => ({ schema: stringRule(rep(n, (i) => `s is "a"*, len(s) <= ${i + 9}`, ", ")) }) },
  { construct: "is", shape: "fan", op: "check", variant: "lengths", about: "4096 short strings under n such conditions and n on the length", sizes: [16, 256, 256], refusable: true, cost: (n) => n, gen: (n) => ({ schema: `${stringRule(rep(n, (i) => `s is "a"*, len(s) <= ${i + 9}`, ", "))}type Root = Array T\n`, data: array(4096, () => 'T("a")') }) },

  {
    construct: "is", shape: "dead", op: "rule-load", about: "a literal of n characters beside one of a character", sizes: [64, 2048, 2048], refusable: true, cost: (n) => n * n,
    gen: (n) => ({ schema: stringRule(`s is "${"b".repeat(n)}" | "a"`) }),
  },

  // ── clause
  { construct: "clause", shape: "fan", op: "rule-load", about: "n types with a rule each", sizes: [125, 8000, 8000], gen: (n) => ({ schema: rep(n, (i) => intRule("a >= 0", `T${i}`)) }) },
  {
    construct: "clause", shape: "wide", op: "rule-load", about: "a rule of n clauses", sizes: [500, 16_000, 16_000],
    gen: (n) => ({ schema: `type T = closed < ${rep(n, (i) => `C${i} Int8`, " | ")} >\n  by "x"\n${rep(n, (i) => `  where C${i}(a): a >= 0\n`)}  ok C0(0)\n  bad C0(-1)\n` }),
  },
  {
    construct: "clause", shape: "wide", op: "check", about: "each of a type's n cases, eight times, a clause for each", sizes: [500, 16_000, 16_000],
    gen: (n) => ({ schema: `type T = closed < ${rep(n, (i) => `C${i} Int8`, " | ")} >\n  by "x"\n${rep(n, (i) => `  where C${i}(a): a >= 0\n`)}  ok C0(0)\n  bad C0(-1)\ntype Root = Array T\n`, data: array(8 * n, (i) => `C${i % n}(1)`) }),
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "texts", about: "n comparisons of two equal strings of 4096·n characters", sizes: [32, 1024, 1024], refusable: true,
    gen: (n) => ({ schema: `type T = closed < T String String >\n  by "x"\n  where T(a, b): ${rep(n, () => "a == b", ", ")}\n  ok T("a", "a")\n  bad T("a", "b")\ntype Root = T\n`, data: `T("${ab(4096 * n)}", "${ab(4096 * n)}")` }),
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "lengths", about: "n conditions on the length of a string of 4096·n characters", sizes: [32, 1024, 1024], refusable: true,
    gen: (n) => ({ schema: stringRule(rep(n, () => "len(s) >= 1", ", ")), type: "T", argument: true, data: ab(4096 * n) }),
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "binders", about: "256 values of n numbers, each number named and read by a condition of its own", sizes: [64, 1024, 1024], refusable: true,
    gen: (n) => ({ schema: `type T = closed < T ${rep(n, () => "Int8", " ")} >\n  by "x"\n  where T(${rep(n, (i) => `a${i}`, ", ")}): ${rep(n, (i) => `a${i} >= 0`, ", ")}\n  ok T(${rep(n, () => "0", ", ")})\n  bad T(${rep(n, () => "-1", ", ")})\ntype Root = Array T\n`, data: array(256, () => `T(${rep(n, () => "1", ",")})`) }),
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "captures", about: "4096 short strings under n `is` with a capture each and n conditions that each read one", sizes: [16, 256, 256], refusable: true, cost: (n) => n,
    gen: (n) => ({ schema: `${stringRule(`${rep(n, (i) => `s is {x${i}: "a"*}`, ", ")}, ${rep(n, (i) => `len(x${i}) >= 0`, ", ")}`)}type Root = Array T\n`, data: array(4096, () => 'T("a")') }),
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "live-captures", about: "20 captures, each of them open in as many readings, on a text of 8192·n characters", sizes: [16, 256, 1024],
    gen: (n) => ({ schema: AB + stringRule(`s is c* {x1: "a"} ${rep(19, (i) => `{x${i + 2}: c}`, " ")}, ${rep(20, (i) => `x${i + 1} == "a"`, ", ")}`), type: "T", argument: true, data: "a".repeat(8192 * n) }),
    // 200 bytes a character, beside 200 MB for a runtime; a crossing kept for each reading and character is 500 and more.
    mostMb: (n) => 200 + (8192 * n * 200) / 2 ** 20,
  },
  {
    construct: "clause", shape: "wide", op: "check", variant: "schema-texts", about: "n short values, and a rule that compares two texts of the schema of 4·n characters", sizes: [2000, 64_000, 128_000],
    gen: (n) => ({ schema: `type T = closed < T String >\n  by "x"\n  where T(s): s is {x: "z"}? "y", (x ?? "${"x".repeat(4 * n)}a") != "${"x".repeat(4 * n)}b"\n  ok T("y")\n  bad T("z")\ntype Root = Array T\n`, data: array(n, () => 'T("y")') }),
  },
  { construct: "clause", shape: "deep", op: "rule-load", about: "not not …, n deep", sizes: DEEP, refusable: true, gen: (n) => ({ schema: stringRule(`${"not ".repeat(n)}1 == 1`) }) },

  // ── literal, comment: only data
  { construct: "literal", shape: "wide", op: "json", about: "self-describing JSON with a hex number of n digits", sizes: [8000, 256_000, 1_024_000], expect: ["haus-json-number", "number-too-long"], gen: (n) => ({ data: `{"_haus": 1, "_value": {"_num": "0x${"f".repeat(n)}"}}` }) },
  { construct: "comment", shape: "wide", op: "format", about: "n payloads with a comment after their record", sizes: [2000, 64_000, 256_000], gen: (n) => ({ data: array(n, () => "T({a:1}/**/)") }) },
]

/** Text of `a` and `b` whose `back`-th character from the end is an `a`: `tail` matches it, so no condition fails before the others are read. */
function matching(n: number, back: number): string {
  const s = ab(n)
  return `${s.slice(0, n - back)}a${s.slice(n - back + 1)}`
}

// ── What is left out ────────────────────────────────────────────────────

/** Places of the matrix without a cell; a part left out stands for all of its kind. The first entry that fits gives the reason. */
export interface LeftOut {
  readonly construct?: readonly Construct[]
  readonly shape?: readonly Shape[]
  readonly op?: readonly Op[]
  readonly why: string
}

const TYPES: readonly Construct[] = ["alias", "spread", "generic", "import", "field", "attribute"]
const RULES: readonly Construct[] = ["function", "pattern", "chars", "binder", "is", "clause"]

export const LEFT_OUT: readonly LeftOut[] = [
  // The operations that don't meet the construct.
  { construct: ["literal", "comment"], op: ["schema-load", "rule-load", "decode", "check", "all-errors", "declarations"], why: "only data: the families of timing.ts cover parsing, and a schema adds nothing" },
  { construct: ["literal"], shape: ["chain", "fan", "diamond", "deep"], why: "a number refers to nothing and has no depth" },
  { construct: ["comment"], shape: ["chain", "fan", "diamond"], why: "a comment refers to nothing" },
  { construct: ["comment"], shape: ["deep"], why: "nested comments: the family comment-nested" },
  { construct: ["literal"], op: ["format", "hash", "plain"], why: "number lengths: the families hex-length and decimal-length, through the canonical form" },
  { construct: ["comment"], op: ["json", "hash", "plain"], why: "a value has no comments" },
  { construct: TYPES, op: ["rule-load", "check"], why: "no rule: schema-load and decode" },
  { construct: RULES, op: ["schema-load", "decode"], why: "a rule: rule-load and check" },
  { construct: [...RULES, "alias", "spread", "generic", "import", "attribute"], op: ["format", "hash", "plain"], why: "these read no schema" },
  { construct: RULES, op: ["json", "all-errors"], why: "the rule engine is the one that check runs" },
  { construct: RULES, op: ["declarations"], why: "declarations leave rules out" },
  { op: ["declarations"], why: "only spreads are written out in the declarations" },
  // The shapes that don't meet the construct.
  { construct: ["alias"], shape: ["diamond", "wide"], why: "an alias names one type: with two it is a record (field) or an application (generic)" },
  { construct: ["import"], shape: ["deep"], why: "imports stand at the top level" },
  { construct: ["chars"], shape: ["deep"], why: "a set has no parentheses" },
  { construct: ["binder"], shape: ["diamond"], why: "the examples a rule must have would be 2^n long" },
  { construct: ["attribute"], shape: ["chain", "diamond"], why: "an attribute refers to nothing" },
  { construct: ["is"], shape: ["chain", "diamond"], why: "a condition matches a bound string, never the capture of another condition" },
  { construct: ["is"], shape: ["deep"], why: "only its pattern nests: pattern/deep" },
  { construct: ["clause"], shape: ["chain", "diamond"], why: "a clause refers to no other" },
  { shape: ["dead"], op: ["decode", "check", "all-errors", "json", "format", "hash", "plain", "declarations"], why: "what has no effect is gone once the schema is loaded" },
  { construct: ["alias", "field"], shape: ["dead"], why: "a type that nothing uses is read as any other: alias/fan, field/fan" },
  { construct: ["attribute"], shape: ["dead"], why: "an attribute never has an effect on what loads: attribute/wide" },
  { construct: ["binder"], shape: ["dead"], why: "names that nothing reads: binder/wide/rule-load/conditions" },
  { construct: ["clause"], shape: ["dead"], why: "a condition always has an effect; what doesn't is an argument (function/dead)" },
  // The rest: another cell does the same work.
  { construct: ["spread", "import"], op: ["decode", "json", "all-errors"], why: "gone once the schema is loaded: field" },
  { construct: ["alias", "generic", "field"], shape: ["fan", "diamond"], op: ["decode", "json", "all-errors"], why: "one value takes one path: chain, or its data would be 2^n long" },
  { construct: ["alias", "generic", "field"], shape: ["deep"], op: ["decode", "json", "all-errors"], why: "written depth is limited to 128: nothing to grow; field/deep covers depth in the data" },
  { construct: ["alias", "generic"], op: ["all-errors", "json"], why: "resolved as in decode; alias/chain/json stands for both" },
  { construct: ["generic"], shape: ["wide"], op: ["decode"], why: "an instance decodes as a record: field/wide" },
  { construct: ["field"], shape: ["chain"], op: ["decode", "json", "all-errors"], why: "a value nests at most 256 deep: field/deep" },
  { construct: ["field"], shape: ["chain", "fan", "diamond"], op: ["format", "hash", "plain"], why: "data has no references: wide and deep" },
  { construct: ["field"], shape: ["deep"], op: ["plain"], why: "the same walk as json" },
  { construct: ["attribute"], op: ["decode", "json"], why: "attributes don't change what is accepted" },
  { construct: ["attribute"], shape: ["fan", "deep"], op: ["all-errors"], why: "the hints of attribute/wide" },
  { construct: ["function"], shape: ["chain", "fan", "wide", "deep"], op: ["check"], why: "a condition's cost is its nodes: function/diamond" },
  { construct: ["pattern"], op: ["check"], why: "once loaded a named pattern is its positions: is/wide and is/fan" },
  { construct: ["chars"], shape: ["chain", "fan", "diamond"], op: ["check"], why: "once loaded a set is its runs: chars/wide" },
  { construct: ["binder"], shape: ["fan", "wide", "deep"], op: ["check"], why: "a value is read by one path of binders: binder/chain" },
  { construct: ["clause"], shape: ["fan", "deep"], op: ["check"], why: "a value meets one clause: clause/wide" },
]

/** Why a place has no cell; undefined if nothing says so. */
export const leftOut = (construct: Construct, shape: Shape, op: Op): string | undefined =>
  LEFT_OUT.find((l) => (l.construct?.includes(construct) ?? true) && (l.shape?.includes(shape) ?? true) && (l.op?.includes(op) ?? true))?.why
