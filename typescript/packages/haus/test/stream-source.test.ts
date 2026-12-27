/** A web stream is given back when the reading ends early: it may hold a connection. */
import { describe, expect, it } from "vitest"
import { parseStream } from "../src/index.js"

/** An endless web stream of `chunk`, and whether it was cancelled. */
const endless = (chunk: string) => {
  const seen = { cancelled: false }
  const source = new ReadableStream<Uint8Array>({
    pull: (c) => c.enqueue(new TextEncoder().encode(chunk)),
    cancel: () => void (seen.cancelled = true),
  })
  return { source, seen }
}

const settled = () => new Promise((done) => setTimeout(done))

describe("a web stream that isn't read to its end", () => {
  it("is cancelled when enough is read", async () => {
    const { source, seen } = endless("1,\n")
    for await (const _ of parseStream(source)) break
    await settled()
    expect(seen.cancelled).toBe(true)
    expect(source.locked).toBe(false)
  })

  it("is cancelled at an error", async () => {
    const { source, seen } = endless("1,, ")
    await expect(async () => {
      for await (const _ of parseStream(source));
    }).rejects.toThrow("expected a value")
    await settled()
    expect(seen.cancelled).toBe(true)
  })

  it("that fails gives its own error", async () => {
    const source = new ReadableStream<Uint8Array>({ pull: (c) => c.error(new Error("connection reset")) })
    await expect(async () => {
      for await (const _ of parseStream(source));
    }).rejects.toThrow("connection reset")
  })
})
