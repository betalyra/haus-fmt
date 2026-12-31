---
title: "@haus-fmt/net"
description: URLs, email addresses and IP addresses. An official package.
---

```haus-schema
import @haus-fmt/net (HttpUrl, Email, Ip)

type Root = { website: HttpUrl, contact: Email, lastSeenFrom: Ip }
```

```haus
{
  website: HttpUrl("https://example.org/"),
  contact: Email("ada@example.org"),
  lastSeenFrom: Ip("2001:db8::1"),
}
```

It is built in, so there is nothing to install. Only Rust (`cargo add haus-fmt-net`) and [Roc](/docs/languages/roc) need it added.

## Types

| Type | Accepts | Example |
|---|---|---|
| `HttpUrl` | a web address: `http://` or `https://` (any case), a host, no userinfo | `HttpUrl("https://example.org/a?b#c")` |
| `Url` | any full URI starting with a scheme, RFC 3986 (also `mailto:`, `urn:`, `http:bla`) | `Url("https://example.org/a?b#c")`, `Url("mailto:ada@example.org")` |
| `Email` | an email address | `Email("first.last+tag@example.org")` |
| `Ipv4` | an IPv4 address | `Ipv4("192.0.2.1")` |
| `Ipv6` | an IPv6 address | `Ipv6("2001:db8::1")` |
| `Ip` | either of the two | `Ip("192.0.2.1")` |

## Common mistakes

| Rejected | Why | Write |
|---|---|---|
| `HttpUrl("example.org")` | the scheme is missing | `HttpUrl("https://example.org")` |
| `HttpUrl("/about")` | not a full address | the whole URL |
| `HttpUrl("http:bla")` | `http` and `https` need `//` and a host | `HttpUrl("https://example.org")` |
| `HttpUrl("https://user:pass@example.org/")` | userinfo (`user@host`) isn't allowed in `HttpUrl` | drop it, or use `Url` |
| `HttpUrl("https://example.org/a b")` | a space | `HttpUrl("https://example.org/a%20b")` |
| `Url("example.org")` | the scheme is missing | `Url("https://example.org")` |
| `Email("jan.@example.org")` | a dot right before the `@` | |
| `Email("jän@example.org")` | only ASCII letters | |
| `Ipv4("01.2.3.4")` | leading zeros | `Ipv4("1.2.3.4")` |
| `Ipv6("fe80::1%eth0")` | it names a network interface | `Ipv6("fe80::1")` |

## What isn't checked

- **Whether it exists.** haus never looks anything up.
- **Whether two spellings mean the same.** `HTTP://Example.org` and `http://example.org` both pass and stay two values.
- **Which scheme `Url` has, or scheme-specific syntax.** `Url` checks RFC 3986 URI syntax only, so `file:`, `javascript:` and `http:bla` pass. Use `HttpUrl` for web addresses: it requires `http://` or `https://` (in any case) and a non-empty host, and rejects `user:pass@host` (RFC 9110 section 4.2.4).
- **The length of a URL.** Check it if your database column has a limit.

The rules: [`schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/extensions/net/schema.haus).
