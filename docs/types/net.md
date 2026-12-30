---
title: "@haus-fmt/net"
description: URLs, email addresses and IP addresses. An official package.
---

```haus-schema
import @haus-fmt/net (Url, Email, Ip)

type Root = { website: Url, contact: Email, lastSeenFrom: Ip }
```

```haus
{
  website: Url("https://example.org/"),
  contact: Email("ada@example.org"),
  lastSeenFrom: Ip("2001:db8::1"),
}
```

It is built in, so there is nothing to install. Only Rust (`cargo add haus-fmt-net`) and [Roc](/docs/languages/roc) need it added.

## Types

| Type | Accepts | Example |
|---|---|---|
| `Url` | a full address, starting with its scheme | `Url("https://example.org/a?b#c")`, `Url("mailto:ada@example.org")` |
| `Email` | an email address | `Email("first.last+tag@example.org")` |
| `Ipv4` | an IPv4 address | `Ipv4("192.0.2.1")` |
| `Ipv6` | an IPv6 address | `Ipv6("2001:db8::1")` |
| `Ip` | either of the two | `Ip("192.0.2.1")` |

## Common mistakes

| Rejected | Why | Write |
|---|---|---|
| `Url("example.org")` | the scheme is missing | `Url("https://example.org")` |
| `Url("/about")` | not a full address | the whole URL |
| `Url("https:example.org")` | `http` and `https` need `//` and a host | `Url("https://example.org")` |
| `Url("https://example.org/a b")` | a space | `Url("https://example.org/a%20b")` |
| `Email("jan.@example.org")` | a dot right before the `@` | |
| `Email("jän@example.org")` | only ASCII letters | |
| `Ipv4("01.2.3.4")` | leading zeros | `Ipv4("1.2.3.4")` |
| `Ipv6("fe80::1%eth0")` | it names a network interface | `Ipv6("fe80::1")` |

## What isn't checked

- **Whether it exists.** haus never looks anything up.
- **Whether two spellings mean the same.** `HTTP://Example.org` and `http://example.org` both pass and stay two values.
- **Which scheme it is.** `file:` and `javascript:` URLs pass too. If a URL comes from someone else, check the scheme before you open it or put it in a link.
- **The length of a URL.** Check it if your database column has a limit.

The rules: [`schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/extensions/net/schema.haus).
