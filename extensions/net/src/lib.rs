//! `@haus-fmt/net`: URLs, email addresses and IP addresses, generated from
//! `schema.haus` (the same file as for every other language).
//!
//! ```
//! let url: haus_net::Url = haus::from_str(r#"Url("https://example.org/a?b#c")"#).unwrap();
//! assert_eq!(url.0, "https://example.org/a?b#c");
//! let ip: haus_net::Ip = haus::from_str(r#"Ip("2001:db8::1")"#).unwrap();
//! assert_eq!(ip.0, "2001:db8::1");
//! ```
//!
//! **The rules.** `Url`, `HttpUrl`, `Email`, `Ipv4`, `Ipv6` and `Ip` have
//! rules in `schema.haus`, in the rule language (spec/rules.md): an absolute
//! URI of RFC 3986, an `http` or `https` URL of RFC 9110 (with a host and no
//! userinfo), an email address as WHATWG HTML's valid email address with
//! RFC 5321's lengths, and the text forms of IPv4 and IPv6 addresses. The
//! generated code checks them on every value of the types the schema
//! decodes or encodes, whatever codecs an application sets. Decoding a value
//! one rejects is `rule-rejected`, with the type's id; encoding one is
//! `cannot-encode`.
//!
//! ```
//! let Err(haus::Error::Decode(e)) = haus::from_str::<haus_net::Ipv4>(r#"Ipv4("192.168.0.256")"#) else { panic!() };
//! assert_eq!(e.code, haus::ErrorCode::RuleRejected);
//! assert_eq!(e.rejection().unwrap().type_id(), "@haus-fmt/net@1#Ipv4");
//! let e = haus::to_string(&haus_net::Email("jan@-example.org".to_owned())).unwrap_err();
//! assert_eq!(e.code, haus::ErrorCode::CannotEncode);
//! ```
//!
//! The values stay their text: the package has no codecs. An application
//! that wants a parsed address (`std::net::IpAddr`) sets a codec of its own
//! in its build script (spec §13.4); it runs after the rule.
//!
//! [`MANIFEST`] and [`SCHEMA`] are the package's files, for a program that
//! compiles schemas at run time (`haus_schema::Package::make`).

haus::include_schema!("schema");

/// The package's manifest, `package.haus`.
pub const MANIFEST: &str = include_str!("../package.haus");
/// The package's schema, `schema.haus`.
pub const SCHEMA: &str = include_str!("../schema.haus");
