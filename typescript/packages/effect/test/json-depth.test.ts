/**
 * The depth limit when schema-based JSON is read is that of the haus value
 * (spec §7.3, §16 "Limits"), whatever brackets JSON writes for it.
 */
import { describe, expect, it } from "vitest"
import { Effect } from "effect"
import { canonical, parse } from "@haus-fmt/haus/internal"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const { schemas } = compileText(`
import std/time (Date)
import std/uuid (Uuid)

type Node = {
  record?: Node,
  maybe?: Maybe Node,
  twice?: Maybe (Maybe Node),
  array?: Array Node,
  map?: Map Node,
  variant?: Shape,
  result?: Result Int32 Node,
  any?: Any,
  maybeAny?: Maybe Any,
  maybeMap?: Maybe (Map Int32),
  maybeDate?: Maybe Date,
  date?: Date,
  uuid?: Uuid,
  secret?: Secret Node,
  maybeSecret?: Maybe (Secret Node),
}

type Shape = < Fields { node?: Node } | Named Node | One (Array Node) | Two Int32 Node | Unit >
type Hidden = { key: Secret (Array Odd) }
type Odd = < Odd { _tag: Int32 } >
type Plain = Result Int32 Odd
type Pair = < Pair Int32 Odd >
type Opt = Maybe Odd
type Opts = Maybe (Maybe Odd)
type Kept = Maybe (Secret (Array Odd))
`)
const Node = schemas["Node"]!

/** Members of a `Node`, and the levels of the haus value of the node with it. */
const MEMBERS: readonly (readonly [string, number])[] = [
  [`"maybe":null`, 1],
  [`"twice":{"_tag":"None"}`, 1],
  [`"variant":{"_tag":"Unit"}`, 1],
  [`"any":{"_tag":"T"}`, 1],
  [`"ignored":[[]]`, 1],
  [`"record":{}`, 2],
  [`"maybe":{}`, 2],
  [`"twice":{"_tag":"Some","value":null}`, 2],
  [`"twice":{"_tag":"Some","value":{}}`, 3],
  [`"array":[]`, 2],
  [`"array":[{}]`, 3],
  [`"map":{}`, 2],
  [`"map":{"k":{}}`, 3],
  [`"variant":{"_tag":"Fields"}`, 2],
  [`"variant":{"_tag":"Fields","node":{}}`, 3],
  [`"variant":{"_tag":"Named"}`, 2],
  [`"variant":{"_tag":"Named","maybe":{}}`, 3],
  [`"variant":{"_tag":"One","value":[]}`, 3],
  [`"variant":{"_tag":"Two","values":[1,{}]}`, 3],
  [`"variant":{"_tag":"New","a":1}`, 2],
  [`"variant":{"_tag":"New","a":[]}`, 3],
  [`"variant":{"_tag":"New","_args":["x"]}`, 2],
  [`"variant":{"_tag":"New","_args":[{"_rec":{}}]}`, 2],
  [`"variant":{"_tag":"New","_args":[[]]}`, 3],
  [`"result":{"_tag":"Err","value":1}`, 2],
  [`"result":{"_tag":"Ok","value":{}}`, 2],
  [`"any":[]`, 2],
  [`"any":{"_rec":{}}`, 2],
  [`"any":{"_tag":"T","_args":["x"]}`, 2],
  [`"any":{"_tag":"T","_args":[{"_rec":{}}]}`, 2],
  [`"any":[[]]`, 3],
  [`"maybeAny":{"_rec":{}}`, 2],
  [`"maybeAny":[]`, 3],
  [`"maybeMap":{"k":1}`, 2],
  [`"date":"2026-01-01"`, 2],
  [`"maybeDate":"2026-01-01"`, 3],
  [`"uuid":"01890a5d-ac96-774b-bcce-b302099a8057"`, 2],
  [`"secret":{}`, 2],
  [`"maybeSecret":{}`, 2],
  [`"maybeSecret":{"array":[]}`, 3],
]

const within = (member: string, n: number) => `${`{"maybe":`.repeat(n)}{${member}}${"}".repeat(n)}`

/** The code and the place of the failure of `f`. */
const refused = (f: Effect.Effect<unknown, { readonly code: string; readonly place?: string | undefined }>): string => {
  const e = Effect.runSync(Effect.flip(f))
  return `${e.code} ${e.place}`
}

describe("the depth limit of schema-based JSON", () => {
  it.each(MEMBERS)("%s: %d levels", (member, levels) => {
    for (let maxDepth = 1; maxDepth <= 8; maxDepth++) {
      if (maxDepth >= levels) {
        const node = Effect.runSync(Haus.fromJson(Node)(within(member, maxDepth - levels), { maxDepth }))
        const write = { maxDepth, revealSecrets: true }
        const value = Effect.runSync(Haus.encodeValue(Node)(node, write))
        expect(value.depth).toBe(maxDepth)
        const again = Effect.runSync(Haus.fromJson(Node)(Effect.runSync(Haus.toJson(Node)(node, write)), { maxDepth }))
        expect(canonical(Effect.runSync(Haus.encodeValue(Node)(again, write)))).toBe(canonical(value))
        if (maxDepth > 1) expect(refused(Haus.toJson(Node)(node, { maxDepth: maxDepth - 1, revealSecrets: true }))).toMatch(/^nesting-too-deep /)
      }
      expect(refused(Haus.fromJson(Node)(within(member, Math.max(maxDepth + 1 - levels, 0)), { maxDepth }))).toMatch(/^nesting-too-deep /)
    }
  })
})

describe("a value without a schema-based JSON form", () => {
  const written = (type: string, text: string) => {
    const schema = schemas[type]!
    return refused(Haus.toJson(schema)(Effect.runSync(Haus.decodeValue(schema)(parse(text))), { revealSecrets: true }))
  }
  it("is at the value's place in the haus value", () => {
    expect(written("Plain", "Ok(Odd { _tag: 1 })")).toBe("no-json-form $[0]")
    expect(written("Pair", "Pair(1, Odd { _tag: 1 })")).toBe("no-json-form $[1]")
    expect(written("Opt", "Some(Odd { _tag: 1 })")).toBe("no-json-form $[0]")
  })
  it("is the secret's error in a secret, without the value", () => {
    expect(written("Hidden", "{ key: [Odd { _tag: 1 }] }")).toBe("invalid-secret $.key")
    expect(written("Kept", "Some([Odd { _tag: 1 }])")).toBe("invalid-secret $[0]")
  })
})
