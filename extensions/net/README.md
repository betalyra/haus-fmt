# @haus-fmt/net

A haus schema package: URLs, email addresses and IP addresses.

> ⚠️ haus is a draft. Everything may still change.

An official package: built into the haus libraries with its rules, so there
is nothing to install (in Rust, add the crate `haus-fmt-net`; other
languages: [extensions](https://github.com/betalyra/haus-fmt/tree/main/extensions)).
Import its types in your schema like any other package's:

```haus
import @haus-fmt/net (HttpUrl, Email, Ip)

type User = { home: HttpUrl, mail: Email, lastSeenFrom: Ip }
```

```haus
{ home: HttpUrl("https://example.org/"), mail: Email("jan@example.org"), lastSeenFrom: Ip("2001:db8::1") }
```

Each type is a string in its tag. The schema gives the rules, in the rule
language ([`schema.haus`](schema.haus)), and every binding checks them,
always: values that break them are rejected (`rule-rejected`, with the type,
such as `@haus-fmt/net@1#Url`).

| Type | Accepts | By |
|---|---|---|
| `HttpUrl` | a web address: `http://` or `https://` (any case), a non-empty host, no userinfo, optional port, path, query and fragment (`https://example.org/a?b#c`) | RFC 9110 section 4.2, section 4.2.4 |
| `Url` | any absolute URI: a scheme, then what RFC 3986 allows; a fragment too (`https://example.org/a?b#c`, `mailto:jan@example.org`, `urn:isbn:9780306406157`, `http:bla`) | RFC 3986 section 3, `URI` |
| `Email` | an email address: a dot-atom local part, `@`, a domain name; at most 64, 253 and 254 characters for the local part, the domain and the whole | WHATWG HTML's valid email address, RFC 5321 |
| `Ipv4` | an IPv4 address in dotted-decimal, no leading zeros (`192.0.2.1`) | RFC 791, RFC 3986's `dec-octet` |
| `Ipv6` | an IPv6 address in a text form of RFC 4291, either case, `::`, an IPv4 tail (`2001:db8::1`, `::ffff:192.0.2.1`) | RFC 4291 section 2.2 |
| `Ip` | either of them | |

What the rules don't do:

- **Nothing is looked up or normalised.** No DNS, no list of schemes or
  top-level domains. `HTTP://Example.org` and `http://example.org`, or
  `2001:DB8::1` and `2001:db8::1`, are valid and stay two values: compare
  them in your code if they should be one.
- **`Url` and `HttpUrl` have no maximum length.** RFC 3986 gives none, so only
  the text limit of haus bounds them (16 Mi characters by default). Check the
  length after decoding if a database column or an HTTP client has one.
- **`Url` accepts any scheme and no scheme-specific syntax.** `Url("http:bla")`,
  `Url("file:///etc/hosts")` and `Url("javascript:…")` are valid RFC 3986 URIs.
  Use `HttpUrl` for web addresses; it restricts the scheme to `http` or `https`
  (any case), requires `://` and a non-empty host, and rejects `userinfo`
  (`user:pass@host`, RFC 9110 section 4.2.4).
- **`Url` and `HttpUrl` are not WHATWG's URL.** Browsers fix up what they're
  given (spaces, backslashes, non-ASCII); they check the text as RFC 3986 and
  RFC 9110 define it, ASCII only, with `%` and two hex digits for anything else.
  Relative references (`/a/b`, `//example.org`) aren't accepted. A host is an IP
  literal in brackets (`[2001:db8::1]`, or IPvFuture: `[v1.x]`) or a registered
  name; `192.0.2.1` is a host, and so is `999.0.0.1`, which RFC 3986 reads as a
  name. Zone ids (`[fe80::1%25eth0]`, RFC 6874) aren't accepted.
- **`Email` is stricter than WHATWG** in the local part: no leading,
  trailing or doubled dot (RFC 5321's Dot-string). No quoted local parts,
  comments, address literals (`jan@[192.0.2.1]`) or internationalised
  addresses. Whether the address exists is the mail server's to say.
- **`Ipv6` has no zone id** (`fe80::1%eth0`): it names an interface, not an
  address.

In TypeScript, `@haus-fmt/haus/net` exports the package value (`net`), the
handles `Url`, `HttpUrl`, `Email`, `Ipv4`, `Ipv6` and `Ip` and their ids (`URL_ID`, `HTTP_URL_ID`, …);
with Effect, `@haus-fmt/effect/net` exports `netAsStrings`, a codec giving
every value of the package as its text.

Other languages: [extensions](https://github.com/betalyra/haus-fmt/tree/main/extensions).
