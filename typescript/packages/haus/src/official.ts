/**
 * The official packages, built into every compile (packages.md §3), each
 * with its rules in its schema, in the rule language (packages.md §6):
 *
 *   @haus-fmt/money  Currency      a tag of three letters A–Z (Money through its Currency)
 *   @haus-fmt/geo    LatLng, BBox  −90 ≤ lat ≤ 90, −180 ≤ lng ≤ 180; a box's south edge not north of its north edge
 *   @haus-fmt/net    Url, HttpUrl, Email, Ipv4, Ipv6, Ip  an absolute URI (RFC 3986), an http/https URL (RFC 9110), an email address, IP addresses' text forms
 *
 * Their rules load and are checked as those of any schema file.
 */
import { GEO_MANIFEST, GEO_SCHEMA, MONEY_MANIFEST, MONEY_SCHEMA, NET_MANIFEST, NET_SCHEMA } from "./official-texts.js"
import { packageOf, type Package } from "./package.js"

const official = (manifest: string, schema: string): Package => packageOf({ manifest, schema }, { kind: "built-in" })

/** `@haus-fmt/money`: exact amounts with a currency. */
export const money: Package = official(MONEY_MANIFEST, MONEY_SCHEMA)
/** `@haus-fmt/geo`: points and boxes on the earth. */
export const geo: Package = official(GEO_MANIFEST, GEO_SCHEMA)
/** `@haus-fmt/net`: URLs, email addresses and IP addresses. */
export const net: Package = official(NET_MANIFEST, NET_SCHEMA)

/** The built-in packages, by name. */
export const OFFICIAL: ReadonlyMap<string, Package> = new Map([money, geo, net].map((p) => [p.name, p]))
