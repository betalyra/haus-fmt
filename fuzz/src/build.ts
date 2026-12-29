/**
 * Differential testing of values built in code (spec §11 "Values built in
 * code", §12; Zig finding Z1): generated value trees are given to each
 * binding as build instructions, built with its constructors, and then
 * written: the canonical form, the hash and the compact writer. A value
 * that isn't a haus value (a number whose text isn't a literal, a bad tag, a
 * key twice, a string with an unpaired surrogate) or is beyond the default
 * limits (§7: a number too long, an exponent too large, nesting too deep)
 * must fail when it is built, with the code of one of its mistakes or limits
 * (with several, any of them: §11, §17); one that isn't must be built and
 * written (writing never fails). All runners must agree on ok or error, and
 * on the output when ok. See ../README.md, "Values built in code".
 *
 *   node fuzz/src/main.ts --build [--count N] [--seed S] [--runners lean,typescript,rust,…]
 *
 * The instructions, one case a line, in prefix order, separated by spaces:
 * `n:HEX` a number from the text of a literal, `s:HEX` a string, `b:HEX` a
 * byte string, `a:N` an array of the N values that follow, `r:N` a record of
 * N fields, each `k:HEX` and a value, `v:HEX:N` a variant, its tag and N
 * arguments. Text is hex of generalized UTF-8 (a lone surrogate as the three
 * bytes UTF-8 would give it). A runner prints `err CODE` when a constructor
 * rejects the value, else `ok C H W`: the canonical form (hex of its UTF-8),
 * the hash and the compact writer's text (hex), each `!CODE` if it fails,
 * or `-` where the binding has no such operation (Swift's hash without
 * CryptoKit); `na` if its strings can't hold the text (a lone surrogate in
 * Rust, Swift and Roc).
 *
 * Lean has no constructors: where every runner builds the value, its
 * canonical form must be what Lean gives for the value written as text, and
 * Lean must read the writer's text as that value too; a number literal every
 * runner rejects (`invalid-number`) must not parse in Lean, when it is
 * written as one token.
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { arr, bytes as hbytes, canonical, hash, num, rec, str, stringify, variant, type Value } from "../../typescript/packages/haus/dist/index.js"
import { allowed, buildCase, type Facts, facts, line, normalized, places, render, smallerTrees, type Tree } from "./build-gen.ts"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { fromWtf8Hex } from "./host-hex.ts"
import { external, type LineRunner } from "./lines.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { noteFinding } from "./shrink-time.ts"

const root = new URL("../..", import.meta.url).pathname

// ── the runners ──────────────────────────────────────────────

/** Builds a tree from its instructions with TypeScript's constructors, and writes it. */
function tsReadLine(l: string): () => Value {
  const tokens = l.split(" ").filter((x) => x !== "")
  let i = 0
  const text = (h: string) => fromWtf8Hex(h)
  const next = (): () => Value => {
    const tok = tokens[i++]!
    const [k, a, b] = tok.split(":") as [string, string, string | undefined]
    switch (k) {
      case "n": return () => num(text(a))
      case "s": return () => str(text(a))
      case "b": return () => hbytes(new Uint8Array(Buffer.from(a, "hex")))
      case "a": {
        const items = Array.from({ length: Number(a) }, next)
        return () => arr(items.map((f) => f()))
      }
      case "r": {
        const fields = Array.from({ length: Number(a) }, () => {
          const key = tokens[i++]!.slice(2)
          return [text(key), next()] as const
        })
        return () => rec(fields.map(([k, f]) => [k, f()] as [string, Value]))
      }
      case "v": {
        const args = Array.from({ length: Number(b) }, next)
        return () => variant(text(a), args.map((f) => f()))
      }
    }
    throw new Error(`bad token ${tok}`)
  }
  return next()
}

const codeOf = (e: unknown): string => {
  const c = (e as { code?: unknown }).code
  if (typeof c === "string") return c
  throw e
}
const hexOf = (s: string) => Buffer.from(s, "utf8").toString("hex")

export async function tsOne(l: string): Promise<string> {
  let v: Value
  try {
    v = tsReadLine(l)()
  } catch (e) {
    return `err ${codeOf(e)}`
  }
  const attempt = async (f: () => string | Promise<string>) => {
    try {
      return await f()
    } catch (e) {
      return `!${codeOf(e)}`
    }
  }
  return `ok ${await attempt(() => hexOf(canonical(v)))} ${await attempt(() => hash(v))} ${await attempt(() => hexOf(stringify(v, { style: "compact" })))}`
}

const typescript: LineRunner & { runAsync(lines: readonly string[]): Promise<string[]> } = {
  name: "typescript",
  run: () => {
    throw new Error("use runAsync")
  },
  async runAsync(lines) {
    const out: string[] = []
    for (const l of lines) {
      try {
        out.push(await tsOne(l))
      } catch (e) {
        out.push(`crash ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300))
      }
    }
    return out
  },
}

const ALL = ["lean", "typescript", "rust", "python", "go", "jvm", "zig", "zig-value", "swift", "roc", "blood"]

const ZIG = join(root, "zig/zig-out/bin/zig-runner")

function runner(name: string): LineRunner {
  switch (name) {
    case "typescript": return typescript
    case "rust": return external("rust", join(root, "fuzz/schema-rust/target/release/build_runner"), [])
    case "python": return external("python", join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/api_runner.py"), "--build"])
    case "go": return external("go", join(root, "fuzz/.build/go-runner"), ["--build"])
    case "jvm": return external("jvm", join(root, "fuzz/.build/jvm-runner/bin/jvm-runner"), ["--build"])
    // The C ABI's builders (`haus_new_*`), and a Zig `Value` made directly, which only the writers check (Z1).
    case "zig": return external("zig", ZIG, ["--build"])
    case "zig-value": return external("zig-value", ZIG, ["--build-value"])
    case "swift": return external("swift", join(root, "fuzz/.build/swift-runner"), ["--build"])
    case "roc": return external("roc", join(root, "fuzz/.build/roc-runner"), ["--build"])
    case "blood": return external("blood", join(root, "fuzz/.build/blood-runner"), ["--build"])
  }
  throw new Error(`unknown runner ${name} (${ALL.join(", ")})`)
}

// ── Lean, through the text of the value ──────────────────────

/** Lean's canonical form of each text (`--canonical-batch`): `ok <canonical>` or `err <code>`. */
function lean(dir: string, texts: readonly string[]): string[] {
  if (texts.length === 0) return []
  mkdirSync(dir, { recursive: true })
  texts.forEach((t, i) => writeFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`), t))
  const p = runProgram("lean", join(root, "spec/lean/.lake/build/bin/haus-ref"), ["--canonical-batch", dir, String(texts.length)], timeoutFor(texts.length))
  const out = (p.stdout ?? "").split("\n").filter((l) => l !== "")
  if (p.status !== 0 || out.length !== texts.length) throw new Error(`lean: exit ${p.status}, ${out.length} lines for ${texts.length}: ${(p.stderr ?? "").slice(0, 300)}`)
  return out.map((l) => {
    if (l.startsWith("ok ")) {
      const vs = JSON.parse(l.slice(3)) as string[]
      return vs.length === 1 ? `ok ${hexOf(vs[0]!)}` : `ok ${vs.length} values`
    }
    const m = /^err \d+ \d+ (\S+)/.exec(l)
    return `err ${m ? m[1] : "?"}`
  })
}

// ── comparing ────────────────────────────────────────────────

/** A runner's result as three outcomes (canonical, hash, writer): a constructor's error is each of them. */
function ops(out: string): [string, string, string] | "na" | string {
  if (out === "na") return "na"
  const e = /^err (\S+)$/.exec(out)
  if (e) return [`!${e[1]}`, `!${e[1]}`, `!${e[1]}`]
  const m = /^ok (\S+) (\S+) (\S+)$/.exec(out)
  if (m) return [m[1]!, m[2]!, m[3]!]
  return out.startsWith("crash") ? out : `unexpected: ${out.slice(0, 200)}`
}

const OPS = ["canonical", "hash", "write"] as const

/**
 * Where a case goes wrong, as a pattern that names the runners and what
 * they did, but not the values (so that a shrunk case keeps it): empty if
 * nothing does.
 */
function pattern(names: readonly string[], outs: readonly string[], f: Facts): string {
  const problems: string[] = []
  const parsed = outs.map(ops)
  parsed.forEach((p, i) => {
    if (typeof p === "string" && p !== "na") problems.push(`${names[i]}: ${p.startsWith("crash") ? "crash" : "bad output"}`)
    if (p === "na" && !f.loneSurrogate) problems.push(`${names[i]}: na, for a value its strings can hold`)
  })
  const all = parsed.flatMap((p, i) => (Array.isArray(p) ? [[names[i]!, p] as const] : []))
  // The codes the spec allows (§11, §17): a value with several mistakes or limits may fail with any of them.
  const codes = allowed(f)
  const expected = [...codes].sort().join("|")
  const token = (x: string) => (x.startsWith("!") ? "!err" : "ok")
  for (let op = 0; op < 3; op++) {
    // `-`: the binding has no such operation (Swift's hash where CryptoKit isn't, on Linux).
    const triples = all.filter(([, t]) => t[op] !== "-")
    // Every runner builds the value, or every runner refuses it.
    const kinds = new Map<string, string[]>()
    for (const [n, t] of triples) kinds.set(token(t[op]!), [...(kinds.get(token(t[op]!)) ?? []), n])
    if (kinds.size > 1) {
      problems.push(`${OPS[op]}: ${[...kinds].map(([k, ns]) => `${ns.join(",")}=${k}`).join(" vs ")}`)
      continue
    }
    // All succeeded: the same text (or hash).
    const values = new Map<string, string[]>()
    for (const [n, t] of triples) if (!t[op]!.startsWith("!")) values.set(t[op]!, [...(values.get(t[op]!) ?? []), n])
    if (values.size > 1) problems.push(`${OPS[op]} differs: ${[...values.values()].map((ns) => ns.join(",")).join(" vs ")}`)
    const got = triples.length ? token(triples[0]![1][op]!) : undefined
    // The spec's verdict: built (and written, which never fails) when there is nothing wrong; refused when there is…
    if (got === "!err" && codes.size === 0) problems.push(`spec ${OPS[op]}: all=!err, expected ok`)
    if (got === "ok" && codes.size > 0) problems.push(`spec ${OPS[op]}: all=ok, expected one of ${expected}`)
    // …with a code the value has, each runner on its own.
    if (got === "!err" && codes.size > 0) {
      const off = triples.filter(([, t]) => !codes.has(t[op]!.slice(1)))
      if (off.length) problems.push(`spec ${OPS[op]}: ${off.map(([n, t]) => `${n}=${t[op]}`).join(",")}, expected one of ${expected}`)
    }
  }
  return problems.join("; ")
}

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    options: {
      count: { type: "string", default: "2000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out/build" },
      runners: { type: "string", default: ALL.join(",") },
      batch: { type: "string", default: "2000" },
      // Seconds of shrinking for the whole run, a quarter of it at most per pattern; what is left unshrunk is reported as found.
      "shrink-seconds": { type: "string", default: "120" },
      build: { type: "boolean", default: false }, // from main.ts
    },
  })
  const count = Number(args.count)
  const seed = Number(args.seed)
  const out = args.out!
  claimFolder(out)
  const wanted = args.runners!.split(",")
  const useLean = wanted.includes("lean")
  const runners = wanted.filter((n) => n !== "lean").map(runner)
  const names = runners.map((r) => r.name)
  const file = join(out, "cases.txt")

  const runAll = async (lines: readonly string[]): Promise<string[][]> => {
    const byRunner: string[][] = []
    for (const r of runners) byRunner.push(r === typescript ? await typescript.runAsync(lines) : r.run(file, lines))
    return lines.map((_, i) => byRunner.map((rs) => rs[i]!))
  }

  /** Lean's checks of a batch: a pattern per case ("" if it agrees). */
  const leanPatterns = (trees: readonly Tree[], results: readonly string[][]): string[] => {
    const pats = trees.map(() => "")
    if (!useLean) return pats
    const texts: string[] = []
    const asks: { i: number; kind: "canonical" | "written" | "reject"; want: string }[] = []
    trees.forEach((t, i) => {
      const f = facts(t)
      const triples = results[i]!.map(ops).filter((p): p is [string, string, string] => Array.isArray(p))
      if (triples.length === 0) return
      const text = render(t)
      const c = triples[0]![0]
      const agreed = triples.every((p) => p[0] === c)
      if (f.mistakes.length === 0 && f.limits.length === 0 && text !== undefined && agreed && !c.startsWith("!")) {
        texts.push(text)
        asks.push({ i, kind: "canonical", want: c })
        const w = triples[0]![2]
        if (!w.startsWith("!")) {
          texts.push(Buffer.from(w, "hex").toString("utf8"))
          asks.push({ i, kind: "written", want: c })
        }
      }
      // A literal that isn't one, written as one token: Lean's parser must reject it too.
      if (f.mistakes.length === 1 && f.mistakes[0] === "invalid-number" && f.limits.length === 0 && text !== undefined && agreed && c === "!invalid-number") {
        const bad = places(t).find((p) => p.node.k === "n" && normalized(p.node.text) === undefined)?.node
        if (bad?.k === "n" && /^-?[0-9][0-9A-Za-z_.+]*$/.test(bad.text)) {
          texts.push(text)
          asks.push({ i, kind: "reject", want: "err" })
        }
      }
    })
    const got = lean(join(out, "lean"), texts)
    asks.forEach((a, k) => {
      const g = got[k]!
      const bad = a.kind === "reject" ? !g.startsWith("err") : g !== `ok ${a.want}`
      if (bad) pats[a.i] = (pats[a.i] ? pats[a.i] + "; " : "") + `lean ${a.kind}: ${g.startsWith("ok ") && a.kind !== "reject" ? "another canonical form" : g}`
    })
    return pats
  }

  const full = async (trees: readonly Tree[]): Promise<{ results: string[][]; pats: string[] }> => {
    const results = await runAll(trees.map(line))
    const lp = leanPatterns(trees, results)
    return { results, pats: trees.map((t, i) => [pattern(names, results[i]!, facts(t)), lp[i]].filter((x) => x).join("; ")) }
  }

  const size = (t: Tree) => line(t).length
  // Shrinking runs every runner (and Lean) on each round's candidates: a time budget for the whole run, and
  // a share of it per pattern, so that one pattern (a chain 1000 deep loses a level a round) can't take it all.
  const shrinkBudget = Number(args["shrink-seconds"]) * 1000
  let shrinkSpent = 0
  const shrink = async (t: Tree, want: string): Promise<Tree> => {
    const start = Date.now()
    const until = start + Math.min(shrinkBudget - shrinkSpent, shrinkBudget / 4)
    let best = t
    for (let round = 0; round < 60 && Date.now() < until; round++) {
      const cands = smallerTrees(best).filter((c) => size(c) < size(best)).slice(0, 400)
      if (cands.length === 0) break
      const { pats } = await full(cands)
      const i = pats.findIndex((p) => p === want)
      if (i < 0) break
      best = cands[i]!
    }
    shrinkSpent += Date.now() - start
    return best
  }

  const rng = new Rng(seed)
  const batch = Number(args.batch)
  const MAX_SHRUNK = 10
  const found = new Map<string, { tree: Tree; count: number }>()
  let built = 0
  let rejected = 0
  let na = 0
  console.log(`seed ${seed}: ${count} values built through ${[...(useLean ? ["lean (through text)"] : []), ...names].join(", ")}`)
  for (let done = 0; done < count; done += batch) {
    const trees = Array.from({ length: Math.min(batch, count - done) }, () => buildCase(rng))
    const { results, pats } = await full(trees)
    for (let i = 0; i < trees.length; i++) {
      const rs = results[i]!
      if (rs.some((x) => x === "na")) na++
      if (rs[0]!.startsWith("ok ") && !rs[0]!.includes(" !")) built++
      else rejected++
      const p = pats[i]!
      if (p === "") continue
      const f = found.get(p)
      if (f) {
        f.count++
        continue
      }
      if (found.size >= MAX_SHRUNK) {
        found.set(p, { tree: trees[i]!, count: 1 })
        continue
      }
      console.error(`disagreement: ${p}; shrinking`)
      noteFinding(p)
      found.set(p, { tree: await shrink(trees[i]!, p), count: 1 })
    }
  }
  console.log(`${built} written by ${names[0]} without an error, ${rejected} with one; ${na} cases some runner can't build (na)`)
  mkdirSync(join(out, "failures"), { recursive: true })
  const reports: string[] = []
  for (const [p, f] of found) {
    const { results } = await full([f.tree])
    const n = reports.length
    writeFileSync(join(out, "failures", `${n}.txt`), line(f.tree) + "\n")
    reports.push(
      `DISAGREEMENT ${p} (${f.count} cases; saved to ${join(out, "failures", `${n}.txt`)}):\n  tree: ${JSON.stringify(f.tree).slice(0, 600)}\n  text: ${JSON.stringify(render(f.tree) ?? "(not writable as text)").slice(0, 600)}\n` +
        results[0]!.map((o, i) => `  ${names[i]!.padEnd(10)} ${o.slice(0, 300)}`).join("\n"),
    )
  }
  writeFileSync(join(out, "failures.txt"), reports.join("\n\n") + "\n")
  if (reports.length === 0) console.log("no disagreements")
  for (const r of reports) console.log(`\n${r}`)
  return reports.length ? 1 : 0
}
