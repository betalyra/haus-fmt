/**
 * `@haus-fmt/net` with Effect: the official package, built into every
 * compile with its rules (in its schema: an absolute URI of RFC 3986, an
 * email address, IPv4 and IPv6 addresses), and a codec for host types.
 *
 *   import { netAsStrings } from "@haus-fmt/effect/net"
 *
 *   const user = yield* Haus.decode(schemas.User, netAsStrings)(text)   // user.home: "https://example.org/"
 *
 * The rules are checked whatever the codecs (`Url("example.org")` fails
 * with `rule-rejected`, also when encoding one); the codec only chooses the
 * host types: a `Url`, `Email`, `Ipv4`, `Ipv6` or `Ip` is its text, and
 * keeps the value (spec §13.4).
 */
import { EMAIL_ID, HTTP_URL_ID, IP_ID, IPV4_ID, IPV6_ID, net, URL_ID } from "@haus-fmt/haus/net"
import { Effect, Schema, SchemaTransformation } from "effect"
import { codecs, CodecTypeId, type Codec } from "./codec.js"

export { EMAIL_ID, HTTP_URL_ID, IP_ID, IPV4_ID, IPV6_ID, net, URL_ID }

/** An absolute URI (RFC 3986), as its text. */
export type Url = string
/** An `http` or `https` URL (RFC 9110), as its text. */
export type HttpUrl = string
/** An email address, as its text. */
export type Email = string
/** An IPv4 address, as its text. */
export type Ipv4 = string
/** An IPv6 address, as its text. */
export type Ipv6 = string
/** An IPv4 or IPv6 address, as its text. */
export type Ip = string

/** A value of the package as its schema decodes it, without the codec: `Url("…")`. */
interface Tagged<Tag extends string> {
  readonly _tag: Tag
  readonly values: readonly [text: string]
}

/** The codec giving the type `id`, whose tag is `tag`, as its text. */
const asText = <Id extends string, Tag extends string>(id: Id, tag: Tag): Codec<{ readonly [K in Id]: string }, Id> => ({
  [CodecTypeId]: [{
    id,
    apply: (base) =>
      (base as Schema.Codec<Tagged<Tag>>).pipe(
        Schema.decodeTo(
          Schema.String,
          SchemaTransformation.transformEffect({
            decode: (v: Tagged<Tag>) => Effect.succeed(v.values[0]),
            encode: (text: string) => Effect.succeed({ _tag: tag, values: [text] as const }),
          }),
        ),
      ),
  }],
})

/**
 * A codec group: every `Url`, `HttpUrl`, `Email`, `Ipv4`, `Ipv6` and `Ip`,
 * inside imported packages too, as its text. A group: a schema with only
 * some of the types takes it too.
 */
export const netAsStrings = codecs(
  asText(URL_ID, "Url"),
  asText(HTTP_URL_ID, "HttpUrl"),
  asText(EMAIL_ID, "Email"),
  asText(IPV4_ID, "Ipv4"),
  asText(IPV6_ID, "Ipv6"),
  asText(IP_ID, "Ip"),
)
