/** What counts as a part of a `Secret`, and its disguise (secrets.ts). */
import assert from "node:assert/strict"
import { test } from "vitest"
import { disguise, secretParts } from "../../src/plain/secrets.ts"
import type { Env } from "../../src/plain/schema-gen.ts"

// Like fuzz.Hidden: a secret record.
const env: Env = new Map([["Hidden", { secret: { record: { closed: false, fields: [{ key: "user", optional: false, type: { builtin: "String" } }, { key: "pin", optional: false, type: { builtin: "UInt16" } }] } } }]])
const text = '{ user: "hello", pin: 70000, value: 12345 }'
const parts = secretParts(env, "Hidden", text)

test("the secret's parts include the key `value`", () => {
  assert.ok(parts.includes("value"))
  assert.ok(parts.includes("hello"))
  assert.ok(parts.includes("70000"))
})

test("disguise keeps the shape", () => {
  assert.equal(disguise("value"), "wbmvf")
  assert.equal(disguise("Zz-09"), "Aa-11")
})

test("a key of a Map above a secret is public, also when a secret holds the same string", () => {
  const env: Env = new Map([["Vault", { map: { secret: { record: { closed: false, fields: [{ key: "id", optional: false, type: { builtin: "Int" } }] } } } }]])
  // "Upper" is a key of the map (public) and a key inside one of the secrets.
  const parts = secretParts(env, "Vault", `{ Upper: { id: "x" }, other: { Upper: 1, id: 2 } }`)
  assert.equal(parts.includes("Upper"), false)
  assert.equal(parts.includes("other"), false)
})
