/**
 * Values built in code (spec §11 "Values built in code", §12): what a line of
 * instructions says, built with TypeScript's constructors and then written.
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
 */
import { arr, bytes as hbytes, canonical, hash, num, rec, str, stringify, variant, type Value } from "../../../typescript/packages/haus/dist/index.js"
import { fromWtf8Hex } from "../plain/host-hex.ts"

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
