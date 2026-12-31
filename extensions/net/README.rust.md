# haus-fmt-net

The haus schema package `@haus-fmt/net` for Rust: URLs, email addresses and IP addresses, `Url("https://example.org/")`.

```toml
[dependencies]
haus-fmt = "0.3"                # imported as haus
haus-fmt-net = "1"

[build-dependencies]
haus-fmt-build = "0.3"
```

> ⚠️ haus is a draft. Everything may still change.

Import its types in your schema like any other package's:

```haus
import @haus-fmt/net (HttpUrl, Url, Email, Ip)
```

The schema gives the shape and, in the rule language, the rules of `HttpUrl`
(an `http` or `https` URL of RFC 9110, with a non-empty host and no userinfo),
`Url` (an absolute URI of RFC 3986), `Email` (WHATWG HTML's valid email address,
the local part a dot-atom, RFC 5321's lengths), `Ipv4`, `Ipv6` and `Ip`
(the text forms of IP addresses), which say which values are valid. The
generated code checks them wherever such a value is decoded or encoded:
`Url("example.org")` is rejected (`rule-rejected`). Each type is a string
in a tag (`haus_net::Url(String)`); the crate has no codecs. A codec of your
own (a `std::net::IpAddr` for an `Ip`) runs after the rule:

```rust
haus_build::Config::new()
    .codec("@haus-fmt/net@1#Ip", "crate::IpAddrCodec")
    .compile("app.schema.haus")?;
```

More: [haus for Rust](https://github.com/betalyra/haus-fmt/tree/main/rust).
