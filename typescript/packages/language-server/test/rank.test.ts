import { parseWithLocations } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { typesOf } from "../src/candidates.js"
import { rank, sampleOf, type Ranked } from "../src/rank.js"
import { compileAlone } from "../src/schemas.js"

const shop = `type Root = Stream Order
// A customer's order.
type Order = { id: Int, customer: String, note?: String }
type User = closed { name: String }
type Options = { verbose?: Bool }
type Labels = Map String
type Same = Order
type Page a = { items: Array a }
type Shape = < Circle { r: Float64 } | Dot >
type Shapes = Array Shape
`
const candidatesOf = (text: string) => {
  const schema = compileAlone(text)
  return typesOf(schema, schema.file.definitions.map((d) => d.name), "shop.schema.haus", "file:///shop.schema.haus")
}
const run = <A>(work: Generator<void, A, void>): A => {
  for (;;) {
    const step = work.next()
    if (step.done === true) return step.value
  }
}
const ranked = (data: string, candidates = candidatesOf(shop)): Ranked[] => run(rank(sampleOf(parseWithLocations(data)), candidates))
const shown = (all: readonly Ranked[]) => all.map((r) => `${r.candidate.offered.type}: ${r.fit}${r.errors === 0 ? "" : ` ${r.errors}`}`)

describe("the types data could have", () => {
  it("are those that describe a whole file, each once", () => {
    const types = candidatesOf(shop)
    expect(types.map((c) => c.offered.type)).toEqual(["Stream Order", "Order", "User", "Options", "Labels", "Shape", "Shapes"])
    expect(types[1]!.offered.doc).toBe("A customer's order.")
  })

  it("are ranked by their errors; those about other data come last", () => {
    expect(shown(ranked('{ id: 1, customer: "Ada" }')).slice(0, 2)).toEqual(["Stream Order: fits", "Order: fits"])
    expect(shown(ranked('{ id: 1, customer: "Ada" }')).slice(2).every((s) => s.includes(": other") || s.startsWith("Labels: errors 1"))).toBe(true)
    // An open record without required fields accepts any record, and says nothing about it.
    expect(shown(ranked("{ id: 1, customer: 2 }")).slice(0, 2)).toEqual(["Stream Order: errors 1", "Order: errors 1"])
    expect(shown(ranked("Circle { r: 1 }"))[0]).toBe("Shape: fits")
    expect(shown(ranked("[Circle { r: 1 }, Dot]"))[0]).toBe("Shapes: fits")
  })

  it("are unchecked when there is no time left", () => {
    expect(run(rank(parseWithLocations("{ id: 1 }"), candidatesOf(shop), -1)).every((r) => r.fit === "unchecked")).toBe(true)
  })
})

describe("a sample of long data", () => {
  it("is its first items", () => {
    const list = parseWithLocations(`[${"{ a: 1 }, ".repeat(100)}]`)
    const cut = sampleOf(list, 95)
    expect([cut.length, cut[0]!.kind === "array" && cut[0]!.items.length]).toEqual([1, 9])
    expect(sampleOf(parseWithLocations("{ a: 1 }, ".repeat(100)), 95)).toHaveLength(9)
    expect(sampleOf(list)).toEqual(list)
  })
})
