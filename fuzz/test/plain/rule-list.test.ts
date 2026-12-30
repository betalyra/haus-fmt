import assert from "node:assert/strict"
import { test } from "vitest"
import { compareDecimals, decimal, differs, ruleList, SIGNED, smaller } from "../../src/plain/rule-list.ts"

const list = ruleList()
const loads = list.files.filter((f) => f.expect![0] === "load ok")
const hex = (s: string) => Buffer.from(s).toString("hex")

test("each file has its expected lines, one for each case, and a type of its own for each", () => {
  assert.ok(loads.length > 0 && list.refused === list.files.length - loads.length)
  for (const f of loads) {
    assert.equal(f.expect!.length, f.cases.length + 1)
    const types = [...f.text.matchAll(/^type (\w+)/gm)].map((m) => m[1]!)
    assert.equal(new Set(types).size, types.length)
    for (const c of f.cases) assert.ok(types.includes(c.type.replace(/^[@=]/, "")), c.type)
  }
  for (const f of list.files) if (!loads.includes(f)) assert.deepEqual([f.cases.length, f.expect!.length], [0, 1])
})

test("every condition is seen to fail, with its own message", () => {
  const never: string[] = []
  for (const f of loads) {
    const failed = new Set(f.cases.map((c, i) => `${c.type.replace(/^[@=]/, "")} ${f.expect![i + 1]!.split(" ")[2] ?? ""}`))
    for (const t of f.text.trimEnd().split("\n\n")) {
      const name = /^type (\w+)/.exec(t)?.[1]
      if (name === undefined || name.startsWith("Bare")) continue
      for (const m of t.matchAll(/^ .*otherwise "(m\d+)"/gm)) if (!failed.has(`${name} ${hex(m[1]!)}`)) never.push(`${name} ${m[0].trim()}`)
    }
  }
  assert.deepEqual(never, [])
})

test("the operators near 2^53 are tried on captures near 2^53", () => {
  const near = SIGNED.filter((v) => v > 2n ** 53n - 50n && v < 2n ** 53n)
  assert.equal(near.length, 5)
  for (const k of near)
    for (const op of ["mod", "div"]) {
      const f = loads.find((x) => x.text.includes(`(x ${op} ${k}) == r`))!
      for (const v of near) assert.ok(f.cases.some((c) => c.s.includes(`"${v},0"`)), `${v} ${op} ${k}`)
    }
})

test("some results, worked out by hand", () => {
  /** What the list wants for a condition and the start of a value of its type. */
  const want = (condition: string, value: string, r: string) => {
    for (const f of loads) {
      const t = f.text.split("\n\n").find((x) => x.includes(` or ${condition} otherwise`))
      if (t === undefined) continue
      const [name, n] = [/^type (\w+)/.exec(t)![1]!, new RegExp(`i != (\\d+) or ${condition.replace(/[()*+?|{}.]/g, "\\$&")} otherwise`).exec(t)![1]!]
      const i = f.cases.findIndex((c) => c.type === `=${name}` && c.s === `${name}(${value}, ${n}, ${r})`)
      if (i >= 0) return f.expect![i + 1]!.replace(/^\d+ /, "").split(" ")[0]
    }
    return undefined
  }
  assert.equal(want("(x mod 9007199254740991) == r", '"2,0"', "2"), "ok")
  assert.equal(want("(x mod 9007199254740991) == r", '"2,0"', "3"), "no")
  assert.equal(want("((-x) mod 9007199254740991) == r", '"2,0"', "9007199254740989"), "ok")
  assert.equal(want("((-x) div 2) == r", '"1,0"', "-1"), "ok")
  assert.equal(want("(a div 2) == r", "-9223372036854775808, 0", "-4611686018427387904"), "ok")
  assert.equal(want("len(t) == r", '"\u{1f600}"', "1"), "ok")
})

test("decimals compare by value", () => {
  for (const [v, w, sign] of [["0.25", "0.250", 0], ["-0.0", "0", 0], ["25e-2", "0.25", 0], ["1e6144", "9", 1], ["-1e-6144", "0", -1], ["9007199254740992.5", "9007199254740993", -1]] as const)
    assert.equal(compareDecimals(decimal(v), decimal(w)), sign, `${v} ${w}`)
})

test("a finding is found, counted and cut down to its condition", () => {
  const f = loads[0]!
  assert.equal(differs(f, f.expect!), undefined)
  assert.deepEqual(differs(f, f.expect!.map((l, i) => (i === 7 || i === 9 ? "x" : l))), { at: 7, count: 2 })
  assert.deepEqual(differs(f, []), { at: 0, count: f.expect!.length })
  const cut = smaller(f, 7).at(-1)!
  assert.deepEqual([cut.cases, cut.expect], [[f.cases[6]], ["load ok", `0 ${f.expect![7]!.slice(2)}`]])
  assert.equal([...cut.text.matchAll(/otherwise "m\d+"/g)].length, 1)
})
