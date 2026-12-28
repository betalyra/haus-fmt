import { parseDocument } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { outlineOf, type Entry } from "../src/index.js"

const { values } = parseDocument('{ id: 1, login: { user: "ada", keys: [Key("x")] } }')
/** `name: detail` of each entry, those inside it indented. */
const shown = (entries: readonly Entry[], indent = ""): string[] => entries.flatMap((e) => [`${indent}${e.name}: ${e.detail}`, ...shown(e.children, `${indent}  `)])

describe("the outline of a data file", () => {
  it("fields, items and payloads with their values", () => {
    expect(shown(outlineOf(values))).toEqual(["id: 1", "login: 2 fields", '  user: "ada"', "  keys: 1 item", "    [0]: Key(…)", '      [0]: "x"'])
  })

  it("of a secret only the places, everywhere inside it", () => {
    const [root] = values
    const login = root?.kind === "record" ? root.fields.get("login") : undefined
    expect(shown(outlineOf(values, (v) => v === login))).toEqual(["id: 1", "login: ", "  user: ", "  keys: ", "    [0]: ", "      [0]: "])
    expect(outlineOf(parseDocument("Hunter2").values, () => true)).toMatchObject([{ name: "[0]", detail: "" }])
  })
})
