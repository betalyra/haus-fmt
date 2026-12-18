---
"@haus-fmt/haus": minor
"@haus-fmt/effect": minor
---

The official package `@haus-fmt/net` is built in, like `@haus-fmt/money` and `@haus-fmt/geo`: `import @haus-fmt/net (Url, Email, Ipv4, Ipv6, Ip)` needs nothing given. `Url` is an absolute URI of RFC 3986 (a fragment allowed, ASCII only), `Email` WHATWG HTML's valid email address with a dot-atom local part and RFC 5321's lengths, `Ipv4` dotted-decimal without leading zeros, `Ipv6` RFC 4291's text forms without a zone id, `Ip` either; their rules are in the package's schema and always checked. `@haus-fmt/haus/net` exports the package value `net`, the handles and their ids (`URL_ID`, …); `@haus-fmt/effect/net` exports `netAsStrings`, a codec giving each of them as its text.
