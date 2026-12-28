/** Values one step smaller than another, for shrinking (schema.ts, and ../next). */
import { arr, bytes, num, rec, str, variant, type Value } from "../../typescript/packages/haus/dist/index.js"

/** Values one step smaller than `v`. */
export function* smaller(v: Value): IterableIterator<Value> {
  switch (v.kind) {
    case "string": {
      const cs = [...v.value]
      if (cs.length > 0) {
        yield str("")
        yield str(cs.slice(0, cs.length >> 1).join(""))
        yield str(cs.slice(cs.length >> 1).join(""))
        for (let i = 0; i < cs.length && i < 40; i++) yield str([...cs.slice(0, i), ...cs.slice(i + 1)].join(""))
      }
      return
    }
    case "bytes":
      if (v.bytes.length > 0) {
        yield bytes(v.bytes.subarray(0, v.bytes.length >> 1))
        yield bytes(v.bytes.subarray(1))
      }
      return
    case "number":
      if (v.text !== "0") yield num("0")
      if (v.text.length > 1) yield num("1")
      return
    case "array":
      yield* v.items
      for (let i = 0; i < v.items.length; i++) yield arr(v.items.filter((_, j) => j !== i))
      for (let i = 0; i < v.items.length; i++) for (const x of smaller(v.items[i]!)) yield arr(v.items.map((y, j) => (j === i ? x : y)))
      return
    case "record": {
      const fs = [...v.fields]
      yield* v.fields.values()
      for (const [k] of fs) yield rec(fs.filter(([j]) => j !== k))
      for (const [k, x] of fs) for (const y of smaller(x)) yield rec(fs.map(([j, z]) => [j, j === k ? y : z] as const))
      return
    }
    case "variant":
      yield* v.args
      for (let i = 0; i < v.args.length; i++) yield variant(v.tag, v.args.filter((_, j) => j !== i))
      for (let i = 0; i < v.args.length; i++) for (const x of smaller(v.args[i]!)) yield variant(v.tag, v.args.map((y, j) => (j === i ? x : y)))
  }
}
