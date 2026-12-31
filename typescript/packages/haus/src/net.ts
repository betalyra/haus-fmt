/**
 * `@haus-fmt/net` (an official package, built into every compile): URLs,
 * email addresses and IP addresses, each a string in its tag. Its schema
 * gives them their rules: an absolute URI of RFC 3986 (`Url`), an `http` or
 * `https` URL of RFC 9110 with a host and no userinfo (`HttpUrl`), an email
 * address (WHATWG HTML's valid email address, the local part a dot-atom,
 * RFC 5321's lengths), an IPv4 address without leading zeros, an IPv6
 * address in a text form of RFC 4291 without a zone id, and either for `Ip`.
 *
 *   import @haus-fmt/net (HttpUrl, Email)                       // in the schema file
 *
 *   import { HttpUrl } from "@haus-fmt/haus/net"
 *   Schema.decode(schema, HttpUrl)(`HttpUrl("https://example.org/")`)   // { _tag: "HttpUrl", values: ["https://example.org/"] }
 *   Schema.decode(schema, HttpUrl)(`HttpUrl("example.org")`)            // Failure: rule-rejected (type @haus-fmt/net@1#HttpUrl)
 *
 * A codec can make each its text: `Codec.make(HttpUrl, { decode: (u) => Result.succeed(u.values[0]), encode: … })`.
 * `net` is the package value.
 */
import { net } from "./official.js"
import { Type, type Host, type TypeLambda } from "./types.js"

export { net }

/** The ids of the package's types (spec §13.3, "Identity"). */
export const URL_ID = "@haus-fmt/net@1#Url"
export const HTTP_URL_ID = "@haus-fmt/net@1#HttpUrl"
export const EMAIL_ID = "@haus-fmt/net@1#Email"
export const IPV4_ID = "@haus-fmt/net@1#Ipv4"
export const IPV6_ID = "@haus-fmt/net@1#Ipv6"
export const IP_ID = "@haus-fmt/net@1#Ip"

/** A text in its tag, as decoded: `Url("https://example.org/")`, the text checked by the type's rule. */
type Text<Tag extends string, H> = {
  readonly _tag: Tag
  readonly values: readonly [text: Host<H, "prelude#String", string>]
}

/** An absolute URI (RFC 3986), a fragment allowed. */
export type Url<H = {}> = Text<"Url", H>
/** An `http` or `https` URL (RFC 9110), with a host and no userinfo. */
export type HttpUrl<H = {}> = Text<"HttpUrl", H>
/** An email address. */
export type Email<H = {}> = Text<"Email", H>
/** An IPv4 address in dotted-decimal. */
export type Ipv4<H = {}> = Text<"Ipv4", H>
/** An IPv6 address in a text form of RFC 4291. */
export type Ipv6<H = {}> = Text<"Ipv6", H>
/** An IPv4 or an IPv6 address. */
export type Ip<H = {}> = Text<"Ip", H>

export interface Url$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof URL_ID, Url<this["hosts"]>>
}
export interface HttpUrl$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof HTTP_URL_ID, HttpUrl<this["hosts"]>>
}
export interface Email$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof EMAIL_ID, Email<this["hosts"]>>
}
export interface Ipv4$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof IPV4_ID, Ipv4<this["hosts"]>>
}
export interface Ipv6$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof IPV6_ID, Ipv6<this["hosts"]>>
}
export interface Ip$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof IP_ID, Ip<this["hosts"]>>
}

/** The handle of `@haus-fmt/net@1#Url`. */
export const Url: Type<Url$, typeof URL_ID> = Type.make(URL_ID)
/** The handle of `@haus-fmt/net@1#HttpUrl`. */
export const HttpUrl: Type<HttpUrl$, typeof HTTP_URL_ID> = Type.make(HTTP_URL_ID)
/** The handle of `@haus-fmt/net@1#Email`. */
export const Email: Type<Email$, typeof EMAIL_ID> = Type.make(EMAIL_ID)
/** The handle of `@haus-fmt/net@1#Ipv4`. */
export const Ipv4: Type<Ipv4$, typeof IPV4_ID> = Type.make(IPV4_ID)
/** The handle of `@haus-fmt/net@1#Ipv6`. */
export const Ipv6: Type<Ipv6$, typeof IPV6_ID> = Type.make(IPV6_ID)
/** The handle of `@haus-fmt/net@1#Ip`. */
export const Ip: Type<Ip$, typeof IP_ID> = Type.make(IP_ID)
