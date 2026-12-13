//! `@haus-fmt/money`: exact amounts with a currency, generated from
//! `schema.haus` (the same file as for every other language).
//!
//! ```
//! let m: haus_money::Money = haus::from_str("Money(19.90, EUR)").unwrap();
//! assert_eq!(m.0.as_str(), "19.90");
//! assert_eq!(m.1, haus::AnyTag::Bare("EUR".parse().unwrap()));
//! ```
//!
//! **The rule.** `Currency` has a rule in `schema.haus`, in the rule
//! language (spec/rules.md): three letters `A`–`Z`, without payload. The
//! generated code checks it on every value of the type the schema decodes
//! or encodes, before any codec, whatever codecs an application sets, so
//! `Money(19.90, Bitcoin)` is `rule-rejected` everywhere, with the type's
//! id. An application that wants another definition defines a type of its
//! own, with its own rule.
//!
//! ```
//! let Err(haus::Error::Decode(e)) = haus::from_str::<haus_money::Money>("Money(19.90, Eur)") else { panic!() };
//! assert_eq!((e.code, e.place()), (haus::ErrorCode::RuleRejected, "$[1]".to_owned()));
//! assert_eq!(e.rejection().unwrap().type_id(), haus_money::CURRENCY_ID);
//! ```
//!
//! `Currency` is an alias of [`haus::AnyTag`] in Rust, the shape only: decoded
//! on its own, it checks no rule. [`CurrencyCode`] is the `Currency` that
//! checks it, so decode a bare currency as that (or as `Coded<CurrencyCodec>`).
//!
//! **The codecs** choose Rust types (spec §13.4), which an application
//! registers in its build script: [`MoneyCodec`] for `Money` and [`CurrencyCodec`]
//! for `Currency`. They apply wherever their types occur, inside other
//! packages' types too, and keep the value: the amount is the exact
//! [`haus::Decimal`], the currency a [`CurrencyCode`]. They run after the
//! schema's check, the rule included, and change nothing of what is
//! rejected: a currency the rule rejects is `rule-rejected` through them
//! too.
//!
//! ```ignore
//! // build.rs
//! haus_build::Config::new()
//!     .codec("@haus-fmt/money@1#Money", "haus_money::MoneyCodec")
//!     .codec("@haus-fmt/money@1#Currency", "haus_money::CurrencyCodec")
//!     .compile("app.schema.haus")
//! ```
//!
//! ```
//! use haus::Codec;
//! use haus_money::{Money, MoneyCodec};
//!
//! let money = MoneyCodec::decode(haus::from_str::<Money>("Money(19.90, EUR)").unwrap()).unwrap();
//! assert_eq!((money.amount.as_str(), money.currency.as_str()), ("19.90", "EUR"));
//! ```
//!
//! [`MANIFEST`] and [`SCHEMA`] are the package's files, for a program that
//! compiles schemas at run time (`haus_schema::Package::make`).

haus::include_schema!("schema");

mod codec;

pub use codec::{CURRENCY_ID, CurrencyCode, CurrencyCodec, MoneyCodec, MoneyValue};

/// The package's manifest, `package.haus`.
pub const MANIFEST: &str = include_str!("../package.haus");
/// The package's schema, `schema.haus`.
pub const SCHEMA: &str = include_str!("../schema.haus");
