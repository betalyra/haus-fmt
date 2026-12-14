/**
 * The rule language through the Effect binding (spec/rules.md): the rules of
 * a schema's own files and of a package's schema, compiled by
 * `@haus-fmt/haus` (`Haus.compile`) and checked on Effect's decode path,
 * haus text and schema-based JSON, as package rules are: a rejection is a
 * HausRuleRejected at the type's place, with the type's id and no rule name.
 */
import { describe, expect, it } from "@effect/vitest"
import { Effect, Exit } from "effect"
import * as Haus from "../src/index.js"
import { compileText, failureOf } from "./support.js"

const GEO = `type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90 otherwise "the latitude is out of range",
    lng in -180..180 otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)`

const APP = `import @acme/geo (LatLng)
type Passengers = closed < Passengers Int32 >
  by "this shop"
  where Passengers(n): n >= 1 and n <= 9 otherwise "1 to 9 passengers"
  ok Passengers(2)
  bad Passengers(10)
type Trip = { seats: Array Passengers, to: LatLng }`

const geo = Effect.runSync(Haus.Package.make({ manifest: `{ name: "@acme/geo", version: "1.0.0" }`, schema: GEO }))
const { schemas } = compileText(APP, { packages: [geo] })
const Trip = schemas.Trip!

describe("rules through the Effect binding", () => {
  it("accepts what the rules accept", () => {
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(Trip)("{ seats: [Passengers(1), Passengers(9)], to: LatLng(1, 2) }")))).toBe(true)
  })
  it("rejects with a HausRuleRejected at the type's place: the schema's own rule and a package's", () => {
    const own = failureOf(Haus.decode(Trip)("{ seats: [Passengers(1), Passengers(10)], to: LatLng(1, 2) }"))
    expect(own).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", type: "./main#Passengers", place: "$.seats[1]", message: "1 to 9 passengers" })
    expect("rule" in own).toBe(false)
    const pkg = failureOf(Haus.decode(Trip)("{ seats: [], to: LatLng(1, 200) }"))
    expect(pkg).toMatchObject({ _tag: "HausRuleRejected", type: "@acme/geo@1#LatLng", place: "$.to", message: "the longitude is out of range" })
    expect((pkg as Haus.HausRuleRejected).toJSON()).not.toHaveProperty("rule")
  })
  it("checks rules when reading schema-based JSON", () => {
    const json = `{"seats": [{"_tag": "Passengers", "value": 0}], "to": {"_tag": "LatLng", "values": [1, 2]}}`
    expect(failureOf(Haus.fromJson(Trip)(json))).toMatchObject({ _tag: "HausRuleRejected", type: "./main#Passengers", place: "$.seats[0]" })
  })
  it("reports a rule's load error at compile", () => {
    const e = failureOf(Haus.Sources.make("main.schema.haus", { "main.schema.haus": `fn unused() = 1\ntype T = < T >` }).pipe(Effect.flatMap(Haus.compile)))
    expect(e).toMatchObject({ code: "rule-invalid" })
  })
})
