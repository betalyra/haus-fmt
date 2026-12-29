//! Rust code from a schema: one item per named type, with `Decode` and
//! `Encode` implementations that check every rule of the schema, and
//! `FromJson` and `ToJson` for its schema-based JSON (spec §16.3).
//!
//! | haus                         | Rust                                     |
//! |------------------------------|------------------------------------------|
//! | `{ a: T, b?: U }`            | `struct { a: T, b: Option<U> }`          |
//! | `< A \| B T \| C { … } >`    | `enum { A, B(T), C { … }, Unknown(…) }`  |
//! | `closed < Tag T U >`         | `struct Tag(T, U)`                       |
//! | `< >`                        | `struct T(haus::AnyTag)`                 |
//! | `Maybe a`, `Result e a`      | `Option<A>`, `Result<A, E>`              |
//! | `Array a`, `Map v`           | `Vec<A>`, `BTreeMap<String, V>`          |
//! | `Any`, `Secret a`            | `haus::Value`, `haus::Secret<A>`         |
//!
//! A definition that writes out a shape (`{ … }`, `< … >`, `< >`) is a Rust
//! type of its own, with or without a rule; one that only names another type
//! (`type UserId = String`, `type Tags = Array String`) is an alias. A `< >`
//! written inline is a `haus::AnyTag`: it has no name and can't have a rule.
//!
//! `@deprecated` types, fields and tags get `#[deprecated]`. The generated
//! code itself allows their use, so only code that touches them is warned.
//!
//! Records and variants written inline get a name from where they are:
//! `Order.status` becomes `OrderStatus`, an array's items `…Item`, a map's
//! values `…Value`, `Result`'s `…Err` and `…Ok`, an argument of a generic
//! type `…1`, `…2`. `Maybe` and `Secret` add nothing, except as the whole
//! type of a definition, whose name that is: `type InPlace = Maybe < … >`
//! names the variant `InPlaceValue`. A type is written inline once: a field or
//! tag that a spread copies has the type generated where it is written
//! (`{ ...Order }` has a `status: OrderStatus`). The record that a tag takes
//! is written out in the enum, unless it has more than 32 fields: then it is
//! a struct of its own, `Placed(EventPlaced)`. The code is built as tokens
//! with `quote!` and printed with `prettyplease`.

use crate::graph::{Naming, Own, Shape, WIDE, can_hold_secret, groups};
use crate::schema::{Attribute, Case, Error, Field, File, PRELUDE, Ty, TypeDef, deprecation, error};
use proc_macro2::{Ident, Literal, Span, TokenStream};
use quote::{ToTokens, format_ident, quote};
use std::collections::{HashMap, HashSet, VecDeque};

/// How the types written inline are named.
pub(crate) const NAMING: Naming = Naming { map: "Value", maybe: None, tag: pascal, key: pascal };

/// A type that a file doesn't define by name: imported, or written inline in
/// a member that a spread copied.
#[derive(Debug, Clone)]
pub struct Imported {
    /// `std/time#Date`, `@haus-fmt/money@1#Money`.
    pub id: String,
    /// The Rust path: `::haus::time::Date`, `::haus_money::Money`.
    pub path: String,
    pub params: usize,
    /// Whether it is a record, for record cases.
    pub shape: Shape,
    /// Whether it is the application's copy of a package's type (the codec
    /// closure). For a type with a codec, the copy runs the codecs inside it
    /// first (spec §13.4: from the inside out).
    pub copy: bool,
    /// Whether the base of a codec for it checks its rule (see
    /// [`crate::graph::Origin`]).
    pub nominal: bool,
    /// Whether it has a `Secret` in it, at any depth.
    pub secret: bool,
    /// For a type written inline: how messages show it (`{ … }`).
    pub inline: Option<String>,
    /// For one written inline in this file: the type of the file it is in.
    pub within: Option<String>,
}

/// A codec: the Rust type (implementing `haus::Codec`) used for the type with this id.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Codec {
    /// `@haus-fmt/money@1#Money`.
    pub id: String,
    /// `crate::codecs::Cents`.
    pub path: String,
}

pub struct Input<'a> {
    pub text: &'a str,
    /// The file's id: `@haus-fmt/money@1`, `order-app/src/order`.
    pub id: &'a str,
    /// Imported types by name.
    pub imports: &'a HashMap<String, Imported>,
    /// What is known of each of the file's own types.
    pub own: &'a HashMap<String, Own>,
    pub codecs: &'a [Codec],
    /// The checks of rules (types implementing `haus::Ruled`), by the id of
    /// the type they are the rule of: checked on the value the schema
    /// decoded, before any codec (rules.md §9.1).
    pub rules: &'a [Codec],
    /// Whether to check that each codec is one for its type (once per output file).
    pub check_codecs: bool,
    /// Whether the file is the application's copy of a package's types (the
    /// codec closure): its types keep their names, as the codecs' inputs.
    /// A copied type's rule sees the value the schema decoded, which the
    /// codecs inside it don't change (packages.md §6).
    pub copy: bool,
}

pub(crate) use crate::schema::unknown_type;
use haus::ErrorCode as Code;

/// The items of a file's types. Which codecs exist is checked before.
pub fn generate(file: &File, input: &Input) -> Result<TokenStream, Error> {
    let codecs = input
        .codecs
        .iter()
        .map(|c| {
            Ok((
                c.id.as_str(),
                rust_path(&c.path)
                    .ok_or_else(|| error(input.text, 0, Code::UnknownType, format!("{} is not a Rust path", c.path)))?,
            ))
        })
        .collect::<Result<HashMap<_, _>, Error>>()?;
    let rules = input
        .rules
        .iter()
        .map(|r| {
            let path = rust_path(&r.path)
                .ok_or_else(|| error(input.text, 0, Code::UnknownType, format!("{} is not a Rust path", r.path)))?;
            Ok((r.id.as_str(), (path, r.path.starts_with("crate::"))))
        })
        .collect::<Result<HashMap<_, _>, Error>>()?;

    let defs: HashMap<&str, &TypeDef> = file.types.iter().map(|d| (d.name.as_str(), d)).collect();
    let mut g = Gen {
        input,
        recursion: recursion(&defs, input.imports),
        cyclic: cyclic_aliases(&defs),
        used_params: used_params(&defs),
        tagged_maybes: tagged_maybes(&defs),
        defs,
        names: file.types.iter().map(|d| d.name.clone()).collect(),
        codecs,
        rules,
        items: vec![],
        inline: VecDeque::new(),
    };
    for def in &file.types {
        let first = g.items.len();
        g.define_named(def)?;
        while let Some((item, ty)) = g.inline.pop_front() {
            g.define(&item, ty, None)?;
        }
        // The types written inline in it come before the type they are in,
        // the innermost first: rustc looks at them in this order, and finds
        // what it needs of the parts known, not one inside another.
        g.items[first..].reverse();
    }

    let checks = g.codecs.iter().filter(|_| input.check_codecs).map(|(id, path)| {
        let message = format!("{path} is a codec for another type than {id}");
        quote! {
            const _: () = ::core::assert!(::haus::same_id(<#path as ::haus::Codec>::ID, #id), #message);
        }
    });
    let items = &g.items;
    Ok(quote! { #(#items)* #(#checks)* })
}

/// The module `__haus_rules` of a file whose types have rules in the rule
/// language (spec/rules.md): the file's compiled rules (`program`, from
/// [`haus::rules::Program::to_bytes`]), read when first used, and for each
/// type with a rule (`name`, `id`, its index in the program) a type
/// implementing [`haus::Ruled`] that checks it. The types' `Decode` and
/// `Encode` check them.
pub fn rule_checks(program: &[u8], types: &[(&str, &str, u32)]) -> TokenStream {
    let bytes = Literal::byte_string(program);
    let checks = types.iter().map(|(name, id, index)| {
        let (ty, index) = (format_ident!("{name}"), *index as usize);
        let doc = format!(" The rule of `{id}` (spec/rules.md).");
        quote! {
            #[doc = #doc]
            pub struct #ty;
            impl ::haus::Ruled for #ty {
                const ID: &'static str = #id;
                fn check(value: &::haus::Value, steps: &mut u64) -> ::std::result::Result<(), ::std::string::String> {
                    PROGRAM.check(#index, value, steps)
                }
            }
        }
    });
    quote! {
        /// The rules of this file's types (spec/rules.md), compiled by haus-fmt-build.
        #[doc(hidden)]
        pub mod __haus_rules {
            static PROGRAM: ::std::sync::LazyLock<::haus::rules::Program> = ::std::sync::LazyLock::new(|| {
                ::haus::rules::Program::from_bytes(#bytes).expect("rules compiled by this version of haus-fmt-build")
            });
            #(#checks)*
        }
    }
}

/// Generated items as a Rust file, for the schema with the id `id`.
pub fn print(tokens: TokenStream, id: &str) -> Result<String, crate::Error> {
    let code = syn::parse2::<syn::File>(tokens)
        .map_err(|e| crate::Error::new(Code::SchemaSyntax, format!("haus-fmt-build generated invalid Rust: {e}")))?;
    // One line, whatever `id` holds: a line break in it would end the comment.
    let id = haus_schema::quote_module(id);
    Ok(format!("// Generated by haus-fmt-build from {id}. Don't edit.\n\n{}", prettyplease::unparse(&code)))
}

/// A Rust path or type, as written in a codec or an import: `crate::codecs::Cents`.
fn rust_path(path: &str) -> Option<TokenStream> {
    syn::parse_str::<syn::Type>(path).ok().map(|t| quote!(#t))
}

/// A type with the codec at `codec`: its target, decoded through it. With
/// `inside`, the type (a copy of a package's) whose other codecs run first,
/// from the inside out (spec §13.4).
fn coded(codec: &TokenStream, inside: Option<&TokenStream>) -> Rs {
    let helper = |name: &str| {
        let (name, value) = (format_ident!("{name}"), format_ident!("{name}_value"));
        let generics = match inside {
            Some(path) => quote!(<#codec, #path>),
            None => quote!(<#codec>),
        };
        (quote!(#name::#generics), quote!(#value::#generics))
    };
    let (de, de_value) = helper(if inside.is_some() { "codec_inside_out" } else { "codec" });
    Rs {
        ty: quote!(<#codec as ::haus::Codec>::Target),
        de: Fun::Path(quote!(::haus::de::#de)),
        de_value: Fun::Path(quote!(::haus::de::#de_value)),
        en: Fun::Path(quote!(::haus::ser::codec::<#codec>)),
        from_json: Fun::Path(quote!(::haus::json::de::#de)),
        from_json_value: Fun::Path(quote!(::haus::json::de::#de_value)),
        to_json: Fun::Path(quote!(::haus::json::ser::codec::<#codec>)),
        shadow: quote!(<#codec as ::haus::Codec>::Base),
    }
}

/// A type with the codec at `codec` and the rule at `rule`, which
/// is checked on its base type before the codec runs (packages.md §6).
fn coded_ruled(codec: &TokenStream, rule: &TokenStream) -> Rs {
    Rs {
        ty: quote!(<#codec as ::haus::Codec>::Target),
        de: Fun::Path(quote!(::haus::de::codec_ruled::<#codec, #rule>)),
        de_value: Fun::Path(quote!(::haus::de::codec_ruled_value::<#codec, #rule>)),
        en: Fun::Path(quote!(::haus::ser::codec_ruled::<#codec, #rule>)),
        from_json: Fun::Path(quote!(::haus::json::de::codec_ruled::<#codec, #rule>)),
        from_json_value: Fun::Path(quote!(::haus::json::de::codec_ruled_value::<#codec, #rule>)),
        to_json: Fun::Path(quote!(::haus::json::ser::codec_ruled::<#codec, #rule>)),
        shadow: quote!(<#codec as ::haus::Codec>::Base),
    }
}

// ── recursion ────────────────────────────────────────────────

/// The number of each type's group: two types of the file are in one if each
/// contains the other directly (not behind an array or map). A reference
/// between two of a group needs a `Box`.
fn recursion<'a>(defs: &HashMap<&'a str, &'a TypeDef>, imports: &HashMap<String, Imported>) -> HashMap<&'a str, u32> {
    fn direct<'a>(ty: &'a Ty, out: &mut Vec<&'a str>) {
        match ty {
            Ty::Name { name, .. } if matches!(name.as_str(), "Array" | "Map") => {}
            Ty::Name { name, args, .. } => {
                out.push(name);
                args.iter().for_each(|a| direct(a, out));
            }
            Ty::Param { .. } => {}
            Ty::Record { fields, .. } => fields.iter().for_each(|f| direct(&f.ty, out)),
            Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).for_each(|t| direct(t, out)),
        }
    }
    let leads = |def: &'a TypeDef| {
        let mut out = vec![];
        direct(&def.ty, &mut out);
        // What a type written inline contains is among what the type it is in does.
        let within = |name: &'a str| match imports.get(name) {
            Some(import) => defs.get(import.within.as_deref()?).map(|d| d.name.as_str()),
            None => Some(name),
        };
        out.into_iter().filter_map(within).collect()
    };
    groups(defs, leads).0
}

/// The named types a type expression refers to without passing through a
/// record or variant (which are types of their own in Rust).
fn aliased<'a>(ty: &'a Ty, out: &mut Vec<&'a str>) {
    if let Ty::Name { name, args, .. } = ty {
        out.push(name);
        args.iter().for_each(|a| aliased(a, out));
    }
}

/// Aliases (definitions that aren't a record or variant) that refer to
/// themselves through other aliases: `type Loop = Maybe Loop`, `type N = Array N`.
fn cyclic_aliases<'a>(defs: &HashMap<&'a str, &'a TypeDef>) -> HashSet<&'a str> {
    let refers = |def: &'a TypeDef| {
        let mut out = vec![];
        aliased(&def.ty, &mut out);
        out.retain(|name| defs.get(name).is_some_and(|d| matches!(d.ty, Ty::Name { .. })));
        out
    };
    groups(defs, refers).1
}

/// The positions of the `Maybe`s that reach themselves only through `Maybe`,
/// `Secret` and names (`type T = Maybe T`): they always use the tagged form
/// in JSON (spec §16.3), so the form never depends on where one starts.
pub(crate) fn tagged_maybes(defs: &HashMap<&str, &TypeDef>) -> HashSet<usize> {
    /// A `Maybe`, by its position, or a definition: each leads to one type at most.
    #[derive(Clone, Copy, PartialEq, Eq, Hash)]
    enum Step<'a> {
        Maybe(usize),
        Name(&'a str),
    }
    /// The first `Maybe` or name in `ty`, inside `Secret`s.
    fn first<'a>(mut ty: &'a Ty, defs: &HashMap<&'a str, &'a TypeDef>) -> Option<Step<'a>> {
        // Only names lead anywhere: records, variants and parameters end the search.
        while let Ty::Name { name, args, pos } = ty {
            match (name.as_str(), args.as_slice()) {
                ("Maybe", [_]) => return Some(Step::Maybe(*pos)),
                ("Secret", [inner]) => ty = inner,
                (name, _) => return defs.get(name).map(|d| Step::Name(&d.name)),
            }
        }
        None
    }
    fn maybes<'a>(ty: &'a Ty, out: &mut Vec<(usize, &'a Ty)>) {
        match ty {
            Ty::Name { name, args, pos } => {
                if let ("Maybe", [arg]) = (name.as_str(), args.as_slice()) {
                    out.push((*pos, arg));
                }
                args.iter().for_each(|a| maybes(a, out));
            }
            Ty::Param { .. } => {}
            Ty::Record { fields, .. } => fields.iter().for_each(|f| maybes(&f.ty, out)),
            Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).for_each(|t| maybes(t, out)),
        }
    }
    let mut all = vec![];
    defs.values().for_each(|d| maybes(&d.ty, &mut all));
    let names = defs.values().map(|d| (Step::Name(&d.name), first(&d.ty, defs)));
    let leads: HashMap<Step, Option<Step>> =
        names.chain(all.iter().map(|&(pos, arg)| (Step::Maybe(pos), first(arg, defs)))).collect();
    // Each step is taken once: a walk that meets itself has found a circle.
    let (mut walked, mut tagged): (HashMap<Step, usize>, HashSet<usize>) = Default::default();
    for (walk, &start) in leads.keys().enumerate() {
        let mut at = Some(start);
        while let Some(step) = at.filter(|step| !walked.contains_key(step)) {
            walked.insert(step, walk);
            at = leads.get(&step).copied().flatten();
        }
        let Some(circle) = at.filter(|step| walked[step] == walk) else { continue };
        let mut step = circle;
        loop {
            if let Step::Maybe(pos) = step {
                tagged.insert(pos);
            }
            match leads[&step] {
                Some(next) if next != circle => step = next,
                _ => break,
            }
        }
    }
    tagged
}

// ── Rust types and their (de)coding ──────────────────────────

/// Decoding or encoding a value `x`: a function to call, or an expression in `x`.
#[derive(Clone)]
enum Fun {
    Path(TokenStream),
    Expr(TokenStream),
}

impl Fun {
    /// A decoder, which also takes the `::haus::Decoder` `__d`, as a
    /// function value: `f`, or `|x, __d| expr`.
    fn value(&self) -> TokenStream {
        self.reader()
    }

    /// A decoder applied to `arg`, with `__d` in scope.
    fn call(&self, arg: TokenStream) -> TokenStream {
        self.read(arg)
    }

    /// An encoder, which also takes the `::haus::Encoder` `__e`, as a
    /// function value: `f`, or `|x, __e| expr`.
    fn encoder(&self) -> TokenStream {
        match self {
            Fun::Path(f) => f.clone(),
            Fun::Expr(e) => quote!(|x, __e| #e),
        }
    }

    /// An encoder applied to `x`, with `__e` in scope.
    fn encode_x(&self) -> TokenStream {
        match self {
            Fun::Path(f) => quote!(#f(x, __e)),
            Fun::Expr(e) => e.clone(),
        }
    }

    /// An encoder applied to `arg`, with `__e` in scope.
    fn encode(&self, arg: TokenStream) -> TokenStream {
        match self {
            Fun::Path(f) => quote!(#f(#arg, __e)),
            Fun::Expr(e) => quote!({ let x = #arg; #e }),
        }
    }

    /// A JSON reader, which also takes the `::haus::Decoder` `__d`, as a
    /// function value: `f`, or `|x, __d| expr`.
    fn reader(&self) -> TokenStream {
        match self {
            Fun::Path(f) => f.clone(),
            Fun::Expr(e) => quote!(|x, __d| #e),
        }
    }

    /// A JSON reader applied to `arg`, with `__d` in scope.
    fn read(&self, arg: TokenStream) -> TokenStream {
        match self {
            Fun::Path(f) => quote!(#f(#arg, __d)),
            Fun::Expr(e) => quote!({ let x = #arg; #e }),
        }
    }
}

/// A Rust type, how to decode it from `x: &Value` and encode `x: &T`, and
/// how to read it from `x: &Json` and write `x: &T` as schema-based JSON. Encoding
/// and writing also take `__e: ::haus::Encoder`, and decoding and reading
/// JSON `__d: ::haus::Decoder`, which count the depth. `de_value` and
/// `from_json_value` decode and read it with the value the schema decoded
/// (`::haus::de::Seen`), which the rules around it are checked on.
struct Rs {
    ty: TokenStream,
    de: Fun,
    de_value: Fun,
    en: Fun,
    from_json: Fun,
    from_json_value: Fun,
    to_json: Fun,
    /// `ty` with every codec's target replaced by its base type: a type that
    /// implements `FromJson` and `ToJson`, and says whether the JSON can be `null`.
    shadow: TokenStream,
}

impl Rs {
    /// A type that implements `Decode`, `Encode`, `FromJson` and `ToJson` itself.
    fn plain(ty: TokenStream) -> Rs {
        Rs::named(ty.clone(), ty)
    }

    /// [`Rs::plain`], with the shadow type given.
    fn named(ty: TokenStream, shadow: TokenStream) -> Rs {
        Rs {
            de: Fun::Path(quote!(<#ty as ::haus::Decode>::decode_with)),
            de_value: Fun::Path(quote!(<#ty as ::haus::Decode>::decode_with_value)),
            en: Fun::Path(quote!(::haus::Encode::encode_with)),
            from_json: Fun::Path(quote!(<#ty as ::haus::FromJson>::from_json_with)),
            from_json_value: Fun::Path(quote!(<#ty as ::haus::FromJson>::from_json_with_value)),
            to_json: Fun::Path(quote!(::haus::ToJson::to_json_with)),
            ty,
            shadow,
        }
    }

    /// Whether the JSON of this type can be `null`, in an implementation of `bound`.
    fn nullable(&self, bound: &str) -> TokenStream {
        let (shadow, bound) = (&self.shadow, format_ident!("{bound}"));
        quote!(<#shadow as ::haus::#bound>::NULLABLE)
    }

    /// A container with helpers `::haus::de::<helper>`, `::haus::ser::<helper>`
    /// and the same in `::haus::json`.
    fn container(ty: TokenStream, shadow: TokenStream, helper: &str, items: &[&Rs]) -> Rs {
        let (helper, value) = (format_ident!("{helper}"), format_ident!("{helper}_value"));
        let (de, en): (Vec<_>, Vec<_>) = items.iter().map(|r| (r.de.value(), r.en.encoder())).unzip();
        let (from, to): (Vec<_>, Vec<_>) = items.iter().map(|r| (r.from_json.reader(), r.to_json.encoder())).unzip();
        let (de_value, from_value): (Vec<_>, Vec<_>) =
            items.iter().map(|r| (r.de_value.value(), r.from_json_value.reader())).unzip();
        Rs {
            ty,
            de: Fun::Expr(quote!(::haus::de::#helper(x, __d, #(#de),*))),
            de_value: Fun::Expr(quote!(::haus::de::#value(::haus::de::#helper(x, __d, #(#de_value),*), __d))),
            en: Fun::Expr(quote!(::haus::ser::#helper(x, __e, #(#en),*))),
            from_json: Fun::Expr(quote!(::haus::json::de::#helper(x, __d, #(#from),*))),
            from_json_value: Fun::Expr(
                quote!(::haus::de::#value(::haus::json::de::#helper(x, __d, #(#from_value),*), __d)),
            ),
            to_json: Fun::Expr(quote!(::haus::json::ser::#helper(x, __e, #(#to),*))),
            shadow,
        }
    }

    fn boxed(self) -> Rs {
        let (ty, shadow, de, from) = (self.ty, self.shadow, self.de.call(quote!(x)), self.from_json.read(quote!(x)));
        let (de_value, from_value) = (self.de_value.call(quote!(x)), self.from_json_value.read(quote!(x)));
        Rs {
            ty: quote!(::std::boxed::Box<#ty>),
            de: Fun::Expr(quote!(#de.map(::std::boxed::Box::new))),
            de_value: Fun::Expr(quote!(::haus::de::boxed_value(#de_value))),
            en: Fun::Expr(self.en.encode(quote!(&**x))),
            from_json: Fun::Expr(quote!(#from.map(::std::boxed::Box::new))),
            from_json_value: Fun::Expr(quote!(::haus::de::boxed_value(#from_value))),
            to_json: Fun::Expr(self.to_json.encode(quote!(&**x))),
            shadow: quote!(::std::boxed::Box<#shadow>),
        }
    }
}

/// A field of a struct or a struct-like variant.
struct FieldRs {
    name: Ident,
    key: String,
    optional: bool,
    rs: Rs,
    /// `#[deprecated]`, or nothing.
    deprecated: TokenStream,
}

impl FieldRs {
    fn decl(&self, visibility: TokenStream) -> TokenStream {
        let (name, ty, deprecated) = (&self.name, &self.rs.ty, &self.deprecated);
        if self.optional {
            quote!(#deprecated #visibility #name: ::std::option::Option<#ty>)
        } else {
            quote!(#deprecated #visibility #name: #ty)
        }
    }

    /// `r.required("key", f)` or `r.optional("key", f)`, `r` being a
    /// record or a JSON object, read as `reading` reads.
    fn read(&self, reading: Reading) -> TokenStream {
        let (key, f) = (&self.key, reading.of(&self.rs).value());
        let how = format_ident!("{}", if self.optional { "optional" } else { "required" });
        quote!(r.#how(#key, #f))
    }

    /// The entry for `ser::record`: `place` is the field (`self.name`), or a
    /// reference to it when `bound` by a pattern (`name`).
    fn en(&self, place: TokenStream, bound: bool) -> TokenStream {
        self.write(&self.rs.en, place, bound)
    }

    /// The entry for `json::ser::object`, as [`FieldRs::en`].
    fn write_json(&self, place: TokenStream, bound: bool) -> TokenStream {
        self.write(&self.rs.to_json, place, bound)
    }

    fn write(&self, f: &Fun, place: TokenStream, bound: bool) -> TokenStream {
        let key = &self.key;
        if self.optional {
            let f = f.encode_x();
            quote!((#key, #place.as_ref().map(|x| #f)))
        } else {
            let value = f.encode(if bound { place } else { quote!(&#place) });
            quote!((#key, ::std::option::Option::Some(#value)))
        }
    }
}

/// The payload of a case, in Rust.
enum Payload<'a> {
    None,
    Tuple(Vec<Rs>),
    Record {
        closed: bool,
        fields: &'a [Field],
        rs: Vec<FieldRs>,
    },
    /// `Tag R` with `R` a record type by name (`Wrap Box`): a record case
    /// (spec §15), whose Rust payload is the named type, `Wrap(Box)`. Its
    /// JSON has the record's members beside `"_tag"`, unless the record has
    /// a field named `_tag` or `_args` (`reserved`).
    Named {
        rs: Box<Rs>,
        shown: String,
        reserved: Option<String>,
    },
}

// ── generation ───────────────────────────────────────────────

struct Gen<'a> {
    input: &'a Input<'a>,
    defs: HashMap<&'a str, &'a TypeDef>,
    /// The group of each type among those that contain each other.
    recursion: HashMap<&'a str, u32>,
    /// Aliases that refer to themselves (`type Loop = Maybe Loop`): Rust
    /// type aliases can't, so they are newtypes.
    cyclic: HashSet<&'a str>,
    /// See [`used_params`].
    used_params: HashMap<&'a str, HashSet<&'a str>>,
    /// The `Maybe`s that always use the tagged form in JSON, by position.
    tagged_maybes: HashSet<usize>,
    codecs: HashMap<&'a str, TokenStream>,
    /// The checks of rules by type id, and whether this crate has it (its
    /// path starts with `crate::`).
    rules: HashMap<&'a str, (TokenStream, bool)>,
    /// Names of generated types, so names for inline types don't clash.
    names: HashSet<String>,
    items: Vec<TokenStream>,
    /// The types written inline in the type defined, to define after it.
    inline: VecDeque<(Item<'a>, &'a Ty)>,
}

/// Where a type expression is: in which definition, and what an inline type there is called.
#[derive(Clone)]
struct At<'a> {
    owner: &'a TypeDef,
    hint: String,
    /// Behind an array or a map: no `Box` needed.
    contained: bool,
}

impl<'a> At<'a> {
    /// A place in this one, where a type written inline is called `hint`.
    fn inside(&self, hint: String) -> At<'a> {
        At { hint, ..self.clone() }
    }

    /// The `i`-th argument of `name`, a type applied here.
    fn argument(&self, name: &str, i: usize) -> At<'a> {
        self.inside(NAMING.argument(name, i, &self.hint, &self.owner.name))
    }

    fn contained(&self) -> At<'a> {
        At { contained: true, ..self.clone() }
    }
}

/// A type being defined: its name, generics and documentation.
struct Item<'a> {
    name: Ident,
    params: Vec<Ident>,
    /// Doc comments.
    doc: TokenStream,
    /// Its attributes: `@deprecated` becomes `#[deprecated]`.
    attrs: &'a [Attribute],
    at: At<'a>,
    /// The check of its rule, if it has one: its `Decode` and `Encode`
    /// check it (packages.md §6), decoding on the value the schema decoded,
    /// built as it decodes, free of codecs (in a copy of a package's types
    /// too: the codecs inside give their base types' values).
    rule: Option<TokenStream>,
}

impl Item<'_> {
    /// `<A, B>`.
    fn generics(&self) -> TokenStream {
        let params = &self.params;
        if params.is_empty() { quote!() } else { quote!(<#(#params),*>) }
    }

    /// `<A: ::haus::<bound>, …>`.
    fn bounded(&self, bound: &str) -> TokenStream {
        let (params, bound) = (&self.params, format_ident!("{bound}"));
        if params.is_empty() { quote!() } else { quote!(<#(#params: ::haus::#bound),*>) }
    }

    /// Doc comments and `#[deprecated]`, if the item or `also` (the
    /// attributes of the only tag of `closed < Tag … >`) say so: Rust allows
    /// one `#[deprecated]`.
    fn header(&self, also: &[Attribute]) -> TokenStream {
        let (doc, deprecated) = (&self.doc, deprecated([self.attrs, also]));
        quote!(#doc #deprecated)
    }

    /// The type definition, after `header`, and its implementations of
    /// `Decode`, `Encode`, `FromJson` and `ToJson`, with `bodies`.
    fn implement(&self, header: TokenStream, definition: TokenStream, bodies: Bodies) -> TokenStream {
        let (name, g) = (&self.name, self.generics());
        let (de_g, en_g) = (self.bounded("Decode"), self.bounded("Encode"));
        let (from_g, to_g) = (self.bounded("FromJson"), self.bounded("ToJson"));
        let Bodies { decode, decode_value, encode, from, from_value, to, nullable } = bodies;
        // The rule, on the value the schema decoded (packages.md §6).
        let (decode, decode_value, encode, from, from_value, to) = match &self.rule {
            None => (decode, decode_value, encode, from, from_value, to),
            Some(rule) => (
                quote!(<Self as ::haus::Decode>::decode_with_value(v, __d).map(|(x, _)| x)),
                quote! {
                    let shape: ::std::result::Result<::haus::de::Seen<Self>, ::haus::DecodeError> = { #decode_value };
                    ::haus::de::ruled_value::<#rule, Self>(shape, __d)
                },
                quote! {
                    let value: ::std::result::Result<::haus::Value, ::haus::EncodeError> = { #encode };
                    ::haus::ser::ruled::<#rule>(value?, __e)
                },
                quote!(<Self as ::haus::FromJson>::from_json_with_value(j, __d).map(|(x, _)| x)),
                quote! {
                    let shape: ::std::result::Result<::haus::de::Seen<Self>, ::haus::DecodeError> = { #from_value };
                    ::haus::de::ruled_value::<#rule, Self>(shape, __d)
                },
                quote! {
                    let __e = ::haus::json::ser::rules_checked(self, __e)?;
                    #to
                },
            ),
        };
        let (from_null, to_null) = match nullable {
            Some((from, to)) => (quote!(const NULLABLE: bool = #from;), quote!(const NULLABLE: bool = #to;)),
            None => (quote!(), quote!()),
        };
        let seen = quote!(::std::result::Result<::haus::de::Seen<Self>, ::haus::DecodeError>);
        quote! {
            #header
            #[derive(Debug, Clone, PartialEq)]
            #[allow(deprecated)]
            #definition

            #[allow(deprecated)]
            impl #de_g ::haus::Decode for #name #g {
                #[allow(unused_variables)]
                fn decode_with(v: &::haus::Value, __d: ::haus::Decoder) -> ::std::result::Result<Self, ::haus::DecodeError> {
                    #decode
                }

                #[allow(unused_variables)]
                fn decode_with_value(v: &::haus::Value, __d: ::haus::Decoder) -> #seen {
                    #decode_value
                }
            }

            #[allow(deprecated)]
            impl #en_g ::haus::Encode for #name #g {
                fn encode_with(&self, __e: ::haus::Encoder) -> ::std::result::Result<::haus::Value, ::haus::EncodeError> {
                    #encode
                }
            }

            #[allow(deprecated)]
            impl #from_g ::haus::FromJson for #name #g {
                #from_null
                #[allow(unused_variables)]
                fn from_json_with(j: &::haus::Json, __d: ::haus::Decoder) -> ::std::result::Result<Self, ::haus::DecodeError> {
                    #from
                }

                #[allow(unused_variables)]
                fn from_json_with_value(j: &::haus::Json, __d: ::haus::Decoder) -> #seen {
                    #from_value
                }
            }

            #[allow(deprecated)]
            impl #to_g ::haus::ToJson for #name #g {
                #to_null
                fn to_json_with(&self, __e: ::haus::Encoder) -> ::std::result::Result<::haus::Json, ::haus::EncodeError> {
                    #to
                }
            }
        }
    }
}

/// The bodies of a type's implementations: `Decode::decode_with` and
/// `decode_with_value` (of `v: &Value` and `__d`), `Encode::encode_with`
/// (of `__e`), `FromJson::from_json_with` and `from_json_with_value` (of
/// `j: &Json` and `__d`) and `ToJson::to_json_with`; and `NULLABLE` in
/// `FromJson` and `ToJson`, if it isn't false.
struct Bodies {
    decode: TokenStream,
    decode_value: TokenStream,
    encode: TokenStream,
    from: TokenStream,
    from_value: TokenStream,
    to: TokenStream,
    nullable: Option<(TokenStream, TokenStream)>,
}

/// What a decoder's body reads: haus (`v`) or schema-based JSON (`j`), and
/// whether it gives the value the schema decoded too (`decode_with_value`,
/// `from_json_with_value`), built from its parts' values.
#[derive(Clone, Copy)]
struct Reading {
    json: bool,
    seen: bool,
}

impl Reading {
    /// The bodies of `decode_with`, `decode_with_value`, `from_json_with`
    /// and `from_json_with_value`, made by `body`.
    fn bodies(body: impl Fn(Reading) -> TokenStream) -> [TokenStream; 4] {
        [(false, false), (false, true), (true, false), (true, true)].map(|(json, seen)| body(Reading { json, seen }))
    }

    /// How it reads a value of `rs`.
    fn of(self, rs: &Rs) -> &Fun {
        match (self.json, self.seen) {
            (false, false) => &rs.de,
            (false, true) => &rs.de_value,
            (true, false) => &rs.from_json,
            (true, true) => &rs.from_json_value,
        }
    }

    /// `Ok(made)`; with the value the schema decoded, which `value` builds
    /// (an `R<Option<Value>>`), `Ok((made, value))`.
    fn ok(self, made: TokenStream, value: TokenStream) -> TokenStream {
        match self.seen {
            false => quote!(::std::result::Result::Ok(#made)),
            true => quote!({
                let __value = #value?;
                ::std::result::Result::Ok((#made, __value))
            }),
        }
    }

    /// The fields `fs` read from `r` (a record or a JSON object), then
    /// `ctor { … }`; its value is built by `value` from an array of the
    /// fields' values (`("key", Some(value))`, `None` for a field missing).
    fn fields(self, fs: &[FieldRs], ctor: TokenStream, value: impl FnOnce(TokenStream) -> TokenStream) -> TokenStream {
        let names = fs.iter().map(|f| &f.name);
        if !self.seen {
            let read = fs.iter().map(|f| f.read(self));
            return self.ok(quote!(#ctor { #(#names: #read?),* }), quote!());
        }
        let (xs, vs) = (numbered("__x", fs.len()), numbered("__v", fs.len()));
        let reads = fs.iter().zip(xs.iter().zip(&vs)).map(|(f, (x, v))| {
            let read = f.read(self);
            match f.optional {
                true => quote!(let (#x, #v) = ::haus::de::optional(#read?);),
                false => quote!(let (#x, #v) = #read?;),
            }
        });
        let entries = fs.iter().zip(&vs).map(|(f, v)| {
            let key = &f.key;
            match f.optional {
                true => quote!((#key, #v)),
                false => quote!((#key, ::std::option::Option::Some(#v))),
            }
        });
        let made = self.ok(quote!(#ctor { #(#names: #xs),* }), value(quote!([#(#entries),*])));
        quote!({ #(#reads)* #made })
    }

    /// The payload values `reads` (each an `R<…>`), then `ctor(…)`; its
    /// value is `tag(…)` with theirs.
    fn values(self, reads: &[TokenStream], ctor: TokenStream, tag: &str) -> TokenStream {
        if !self.seen {
            return self.ok(quote!(#ctor(#(#reads?),*)), quote!());
        }
        let (xs, vs) = (numbered("__x", reads.len()), numbered("__v", reads.len()));
        let made = self.ok(quote!(#ctor(#(#xs),*)), quote!(::haus::de::tagged_value(#tag, __d, [#(#vs),*])));
        quote!({ #(let (#xs, #vs) = #reads?;)* #made })
    }

    /// A value of a tag without payload: `ctor`, whose value is `tag`.
    fn bare(self, ctor: TokenStream, tag: &str) -> TokenStream {
        self.ok(ctor, quote!(::haus::de::tagged_value(#tag, __d, [])))
    }

    /// The payload values `a0`, `a1`, … of a positional case with `types`
    /// (the case's `items`), as bound by [`tuple_bind`] (haus) or
    /// [`tuple_json_bind`] (JSON).
    fn args(self, items: &[Rs]) -> Vec<TokenStream> {
        let n = Literal::usize_unsuffixed(items.len());
        items
            .iter()
            .zip(vars(items.len()))
            .enumerate()
            .map(|(i, (r, var))| {
                let (i, f) = (Literal::usize_unsuffixed(i), self.of(r).value());
                match self.json {
                    false => quote!(::haus::de::arg::<#n, _>(tag, #i, #var, __d, #f)),
                    true => quote!(::haus::json::de::arg::<#n, _>(#i, #var, __d, #f)),
                }
            })
            .collect()
    }

    /// The record of a record case whose record is a named type (`rs`),
    /// read from the case's payload (haus) or its tag's object (JSON).
    fn record_arg(self, rs: &Rs, shown: &str) -> TokenStream {
        let f = self.of(rs).value();
        match self.json {
            false => quote!(::haus::de::record_arg(tag, args, __d, #shown, #f)),
            true => quote!(::haus::json::de::record_case(j, __d, #f)),
        }
    }

    /// An unknown tag of an open variant, kept: `Self::Unknown(…)`.
    fn unknown(self) -> TokenStream {
        let read = match self.json {
            false => quote!(::haus::de::unknown(tag, args, __d)?),
            true => quote!(r.unknown(tag)?),
        };
        let made = self.ok(quote!(Self::Unknown(__u)), quote!(::haus::de::unknown_value(&__u, __d)));
        quote!({ let __u = #read; #made })
    }
}

impl<'a> Gen<'a> {
    fn fail<T>(&self, pos: usize, code: Code, reason: impl Into<String>) -> Result<T, Error> {
        Err(error(self.input.text, pos, code, reason))
    }

    fn define_named(&mut self, def: &'a TypeDef) -> Result<(), Error> {
        // A stream is a file of values, read with `haus::from_str_all`: no type of its own.
        if let Ty::Name { name, args, pos } = &def.ty
            && name == "Stream"
        {
            return match args.as_slice() {
                [Ty::Name { .. }] => Ok(()),
                _ => self.fail(*pos, Code::WrongArity, "Stream takes one named type: type Events = Stream Event"),
            };
        }
        if reserved(&def.name) {
            let name = &def.name;
            let reason = format!("the type name `{name}` can't be a Rust type: `{name}` is reserved in Rust");
            return self.fail(def.pos, Code::DuplicateType, reason);
        }
        self.params(def)?;
        let id = format!("{}#{}", self.input.id, def.name);
        // A type with a codec: its name is the codec's host type, so that decoding
        // as it runs the codec (spec §13.4), and the type without the codec is
        // `<Name>Base`, the codec's `Base`. A copy of a package's types keeps its
        // names: its types are what the codecs of the package's types take.
        let codec = (self.codecs.get(id.as_str()))
            .filter(|_| !self.input.copy && def.params.is_empty())
            .cloned()
            .map(|codec| self.base_name(def).map(|base| (codec, base)))
            .transpose()?;
        let base = codec.as_ref().map_or(def.name.clone(), |(_, base)| base.clone());
        let note = match &codec {
            Some(_) => format!("haus type `{id}` without its codec: [`{}`] decodes with the codec.", def.name),
            None => format!("haus type `{id}`."),
        };
        // The schema's comment is text, not links to Rust items.
        let own: Vec<String> = def.doc.lines().map(plain_text).collect();
        // The type checks its rule itself: a rule stands on a variant (rules.md §2.2), never an alias.
        let rule = self.rules.get(id.as_str()).filter(|_| def.params.is_empty());
        let item = Item {
            name: format_ident!("{base}"),
            params: def.params.iter().map(|p| param(p)).collect(),
            doc: docs(own.iter().map(String::as_str).chain(["", &note]).skip_while(|l| l.is_empty())),
            attrs: &def.attrs,
            at: At { owner: def, hint: def.name.clone(), contained: false },
            rule: rule.map(|(rule, _)| rule.clone()),
        };
        self.define(&item, &def.ty, Some(&id))?;
        if let Some((codec, base)) = codec {
            let name = format_ident!("{}", def.name);
            let note = format!("haus type `{id}`, decoded and encoded with its codec `{codec}` (spec §13.4).");
            let without = format!("Without the codec it is [`{base}`].");
            let lines = own.iter().map(String::as_str).chain(["", &note, "", &without]);
            let (doc, deprecated) = (docs(lines.skip_while(|l| l.is_empty())), deprecated([def.attrs.as_slice()]));
            self.items.push(quote! { #doc #deprecated pub type #name = ::haus::Coded<#codec>; });
        }
        Ok(())
    }

    /// The name of the type without its codec, for a type `def` with one: `MoneyBase`.
    fn base_name(&mut self, def: &TypeDef) -> Result<String, Error> {
        let base = format!("{}Base", def.name);
        match self.names.insert(base.clone()) {
            true => Ok(base),
            false => self.fail(
                def.pos,
                Code::DuplicateType,
                format!("{} has a codec, so the type without it would be called {base}, which is taken", def.name),
            ),
        }
    }

    /// The type parameters of `def` become Rust type parameters in Pascal
    /// case (`item` → `Item`): each must be a name Rust takes, other than the
    /// type's own and the other parameters'. Reported at the type, as the
    /// schema's own parameter errors are.
    fn params(&self, def: &TypeDef) -> Result<(), Error> {
        let mut seen: HashMap<String, &str> = HashMap::new();
        for p in &def.params {
            let rust = pascal(p);
            let place = format!("in {}, the type parameter `{p}` becomes the Rust type parameter `{rust}`", def.name);
            let reason = if reserved(&rust) {
                format!("{place}, which is reserved in Rust")
            } else if rust == def.name {
                format!("{place}, the name of the type itself")
            } else if let Some(first) = seen.insert(rust.clone(), p) {
                format!(
                    "in {}, the type parameters `{first}` and `{p}` both become the Rust type parameter `{rust}`",
                    def.name
                )
            } else {
                continue;
            };
            return self.fail(def.pos, Code::InvalidParameter, reason);
        }
        // An alias may leave one out, a struct or an enum may not.
        let used = &self.used_params[def.name.as_str()];
        let alias = matches!(def.ty, Ty::Name { .. }) && !self.cyclic.contains(def.name.as_str());
        match def.params.iter().find(|p| !alias && !used.contains(p.as_str())) {
            Some(p) => {
                let reason = format!(
                    "in {}, the type parameter `{p}` is not used, which Rust doesn't allow: remove it",
                    def.name
                );
                self.fail(def.pos, Code::InvalidParameter, reason)
            }
            None => Ok(()),
        }
    }

    /// A type parameter of the definition at `at` whose Rust name is `name`,
    /// the name of a type used in it, which it would hide: an error at `pos`.
    fn hidden_by_param(&self, name: &str, what: &str, pos: usize, at: &At<'a>) -> Result<(), Error> {
        match at.owner.params.iter().find(|p| pascal(p) == name) {
            Some(p) => self.fail(
                pos,
                Code::InvalidParameter,
                format!(
                    "in {}, the type parameter `{p}` becomes the Rust type parameter `{name}`, which hides {what} \
                     {name} used here",
                    at.owner.name
                ),
            ),
            None => Ok(()),
        }
    }

    /// The item for a type, with its id if it has one.
    fn define(&mut self, item: &Item<'a>, ty: &'a Ty, id: Option<&str>) -> Result<(), Error> {
        let (header, name, g) = (item.header(&[]), &item.name, item.generics());
        let (code, nominal) = match ty {
            Ty::Record { closed, fields, .. } => (self.record(item, *closed, fields)?, true),
            Ty::Variant { closed: false, cases, .. } if cases.is_empty() && id.is_some() => {
                // With and without a rule, so that a rule changes no Rust type.
                let code = self.wrapper(item, Rs::plain(quote!(::haus::AnyTag)), None);
                let display = quote! {
                    #[allow(deprecated)]
                    impl ::std::fmt::Display for #name {
                        /// The tag, as [`haus::AnyTag`] shows it.
                        fn fmt(&self, f: &mut ::std::fmt::Formatter<'_>) -> ::std::fmt::Result {
                            ::std::fmt::Display::fmt(&self.0, f)
                        }
                    }
                };
                (quote! { #code #display }, true)
            }
            // Written inline: it has no name of its own in the schema.
            Ty::Variant { closed: false, cases, .. } if cases.is_empty() => {
                (quote! { #header pub type #name #g = ::haus::AnyTag; }, false)
            }
            Ty::Variant { closed: true, cases, .. } if cases.len() == 1 => (self.single(item, &cases[0])?, true),
            Ty::Variant { closed, cases, .. } => (self.variant(item, *closed, cases, id.is_some())?, true),
            ty if id.is_some() && self.cyclic.contains(item.name.to_string().as_str()) => {
                (self.newtype(item, ty)?, true)
            }
            ty => {
                let target = self.lower(ty, &item.at)?.ty;
                (quote! { #header #[allow(deprecated)] pub type #name #g = #target; }, false)
            }
        };
        // Structs and enums carry their id; aliases can't.
        let id = id.filter(|_| nominal).map(|id| {
            quote! {
                #[allow(deprecated)]
                impl #g #name #g {
                    /// The type's id (spec §13.3).
                    #[allow(dead_code)]
                    pub const ID: &'static str = #id;
                }
            }
        });
        self.items.push(quote! { #code #id });
        Ok(())
    }

    /// A Rust type for a type expression.
    fn lower(&mut self, ty: &'a Ty, at: &At<'a>) -> Result<Rs, Error> {
        match ty {
            Ty::Param { name, .. } if at.owner.params.contains(name) => {
                let p = param(name);
                Ok(Rs::plain(quote!(#p)))
            }
            Ty::Param { name, pos } => {
                self.fail(*pos, Code::UnknownParameter, format!("unknown type parameter {name}"))
            }
            Ty::Record { .. } | Ty::Variant { .. } => self.inline(ty, at),
            Ty::Name { name, args, pos } => self.named(name, args, *pos, at),
        }
    }

    fn named(&mut self, name: &str, args: &'a [Ty], pos: usize, at: &At<'a>) -> Result<Rs, Error> {
        let arity = |params: usize| {
            (args.len() != params).then(|| format!("{name} takes {params} argument(s), found {}", args.len()))
        };
        let (id, path, params, copy, checks_itself) = if let Some(def) = self.defs.get(name) {
            let ident = format_ident!("{name}");
            let nominal = match &def.ty {
                Ty::Record { .. } => true,
                Ty::Variant { closed, cases, .. } => *closed || !cases.is_empty(),
                Ty::Name { .. } | Ty::Param { .. } => self.cyclic.contains(name),
            };
            (format!("{}#{name}", self.input.id), quote!(#ident), def.params.len(), false, nominal)
        } else if let Some(imp) = self.input.imports.get(name) {
            let path = rust_path(&imp.path).ok_or_else(|| {
                error(self.input.text, pos, Code::UnknownType, format!("{} is not a Rust path", imp.path))
            })?;
            // A package's type checks the rule its crate carries; the program's own it can't.
            let carried = self.rules.get(imp.id.as_str()).is_some_and(|(_, program)| !program);
            (imp.id.clone(), path, imp.params, imp.copy, imp.nominal && (carried || imp.copy))
        } else if let Some(&(_, params)) = PRELUDE.iter().find(|(n, _)| *n == name) {
            // A codec for a prelude type applies to every use of it (spec §13.4: `prelude#Decimal`).
            let codec = self.codecs.get(format!("prelude#{name}").as_str()).filter(|_| params == 0);
            return match (arity(params), codec) {
                (Some(reason), _) => self.fail(pos, Code::WrongArity, reason),
                (None, Some(codec)) => Ok(coded(codec, None)),
                (None, None) => self.prelude(name, args, pos, at),
            };
        } else {
            return self.fail(pos, Code::UnknownType, unknown_type(name));
        };
        if let Some(reason) = arity(params) {
            return self.fail(pos, Code::WrongArity, reason);
        }
        // A type of this file is named by its bare name, which a parameter could hide.
        if self.defs.contains_key(name) {
            self.hidden_by_param(name, "the type", pos, at)?;
        }
        // The rule, where the codec's base may be a type that doesn't check
        // it itself: `haus::AnyTag` instead of the struct for a `< >`
        // (packages.md §6).
        let rule = self.rules.get(id.as_str()).filter(|_| args.is_empty() && !checks_itself).map(|(r, _)| r.clone());
        if let Some(codec) = self.codecs.get(id.as_str()).filter(|_| args.is_empty()) {
            // A package's type that contains other codecs' types is copied: the
            // copy runs those codecs first, at their own places (spec §13.4).
            return Ok(match rule {
                Some(rule) => coded_ruled(codec, &rule),
                None => coded(codec, copy.then_some(&path)),
            });
        }
        // An inline type in an argument is named after its place, as in Roc: `Inner1`.
        let args = args
            .iter()
            .enumerate()
            .map(|(i, a)| self.lower(a, &at.argument(name, i)))
            .collect::<Result<Vec<_>, _>>()?;
        let (tys, shadows) = (args.iter().map(|r| &r.ty), args.iter().map(|r| &r.shadow));
        let rs = match args.is_empty() {
            true => Rs::plain(path),
            false => Rs::named(quote!(#path<#(#tys),*>), quote!(#path<#(#shadows),*>)),
        };
        let within = self.input.imports.get(name).and_then(|i| i.within.as_deref()).unwrap_or(name);
        let group = |name: &str| self.recursion.get(name);
        let recursive = group(within).is_some_and(|g| group(&at.owner.name) == Some(g));
        Ok(if recursive && !at.contained { rs.boxed() } else { rs })
    }

    fn prelude(&mut self, name: &str, args: &'a [Ty], pos: usize, at: &At<'a>) -> Result<Rs, Error> {
        let scalar = |ty: TokenStream| Ok(Rs::plain(ty));
        match name {
            "Bool" => scalar(quote!(bool)),
            "String" => scalar(quote!(::std::string::String)),
            "Bytes" => scalar(quote!(::haus::Bytes)),
            "Int" => scalar(quote!(::haus::Int)),
            "Decimal" => scalar(quote!(::haus::Decimal)),
            "Int8" | "Int16" | "Int32" | "Int64" => scalar(format_ident!("i{}", &name[3..]).into_token_stream()),
            "UInt8" | "UInt16" | "UInt32" | "UInt64" => scalar(format_ident!("u{}", &name[4..]).into_token_stream()),
            "Float32" | "Float64" => scalar(format_ident!("f{}", &name[5..]).into_token_stream()),
            "Any" => scalar(quote!(::haus::Value)),
            "Secret" => {
                let inner = self.lower(&args[0], &at.argument(name, 0))?;
                let (ty, shadow, de, en) = (&inner.ty, &inner.shadow, inner.de.value(), inner.en.encoder());
                let (from, to) = (inner.from_json.reader(), inner.to_json.encoder());
                let (de_value, from_value) = (inner.de_value.value(), inner.from_json_value.reader());
                let what = format!("Secret {}", written(&args[0], self.input.imports));
                Ok(Rs {
                    ty: quote!(::haus::Secret<#ty>),
                    de: Fun::Expr(quote!(::haus::de::secret(x, __d, #what, #de))),
                    de_value: Fun::Expr(quote!(::haus::de::secret_value(::haus::de::secret(x, __d, #what, #de_value)))),
                    en: Fun::Expr(quote!(::haus::ser::secret(x, __e, #what, #en))),
                    from_json: Fun::Expr(quote!(::haus::json::de::secret(x, __d, #what, #from))),
                    from_json_value: Fun::Expr(quote!(::haus::de::secret_value(::haus::json::de::secret(
                        x,
                        __d,
                        #what,
                        #from_value
                    )))),
                    to_json: Fun::Expr(quote!(::haus::json::ser::secret(x, __e, #what, #to))),
                    shadow: quote!(::haus::Secret<#shadow>),
                })
            }
            "Array" => {
                let item = self.lower(&args[0], &at.argument(name, 0).contained())?;
                let (ty, shadow) = (&item.ty, &item.shadow);
                Ok(Rs::container(quote!(::std::vec::Vec<#ty>), quote!(::std::vec::Vec<#shadow>), "array", &[&item]))
            }
            "Map" => {
                let value = self.lower(&args[0], &at.argument(name, 0).contained())?;
                let (ty, shadow) = (&value.ty, &value.shadow);
                Ok(Rs::container(
                    quote!(::std::collections::BTreeMap<::std::string::String, #ty>),
                    quote!(::std::collections::BTreeMap<::std::string::String, #shadow>),
                    "map",
                    &[&value],
                ))
            }
            "Maybe" => {
                let some = self.lower(&args[0], &at.argument(name, 0))?;
                let (ty, shadow) = (&some.ty, &some.shadow);
                let (from, to) = (some.from_json.reader(), some.to_json.encoder());
                let from_value = some.from_json_value.reader();
                // `true` forces the tagged form, as for an inner type whose JSON can be null.
                let (from_null, to_null) = match self.tagged_maybes.contains(&pos) {
                    true => (quote!(true), quote!(true)),
                    false => (some.nullable("FromJson"), some.nullable("ToJson")),
                };
                Ok(Rs {
                    from_json: Fun::Expr(quote!(::haus::json::de::maybe(x, __d, #from_null, #from))),
                    from_json_value: Fun::Expr(quote!(::haus::de::maybe_value(
                        ::haus::json::de::maybe(x, __d, #from_null, #from_value),
                        __d
                    ))),
                    to_json: Fun::Expr(quote!(::haus::json::ser::maybe(x, __e, #to_null, #to))),
                    ..Rs::container(
                        quote!(::std::option::Option<#ty>),
                        quote!(::std::option::Option<#shadow>),
                        "maybe",
                        &[&some],
                    )
                })
            }
            "Result" => {
                let (err, ok) =
                    (self.lower(&args[0], &at.argument(name, 0))?, self.lower(&args[1], &at.argument(name, 1))?);
                let (e, a, e_shadow, a_shadow) = (&err.ty, &ok.ty, &err.shadow, &ok.shadow);
                Ok(Rs::container(
                    quote!(::std::result::Result<#a, #e>),
                    quote!(::std::result::Result<#a_shadow, #e_shadow>),
                    "result",
                    &[&ok, &err],
                ))
            }
            _ => self.fail(
                pos,
                Code::MisplacedStream,
                format!("{name} is only allowed as the whole type of a definition"),
            ),
        }
    }

    /// A record or variant written inline: a type of its own, named after where it is.
    fn inline(&mut self, ty: &'a Ty, at: &At<'a>) -> Result<Rs, Error> {
        let name = at.hint.clone();
        if !self.names.insert(name.clone()) {
            return self.fail(
                ty.pos(),
                Code::DuplicateType,
                format!("the inline type here would be called {name}, which is taken; give it a name"),
            );
        }
        self.hidden_by_param(&name, "the inline type", ty.pos(), at)?;
        let mut used = HashSet::new();
        params_in(ty, &mut used);
        let item = Item {
            name: format_ident!("{name}"),
            params: at.owner.params.iter().filter(|p| used.contains(p.as_str())).map(|p| param(p)).collect(),
            doc: docs([format!("`{name}`, inline in {}.", at.owner.name).as_str()].into_iter()),
            attrs: &[],
            at: At { hint: name, ..at.clone() },
            rule: None,
        };
        let (ident, g) = (&item.name, item.generics());
        let rs = Rs::plain(quote!(#ident #g));
        self.inline.push_back((item, ty));
        Ok(rs)
    }

    /// The fields of the record `place` (`Reactions`, `tag Circle of Shape`):
    /// two keys that become one Rust name are an error, before any code.
    fn fields(&mut self, fields: &'a [Field], at: &At<'a>, place: &str) -> Result<Vec<FieldRs>, Error> {
        if let Some((pos, clash)) = crate::field_clash(fields, |k| field_ident(k).to_string(), place, "Rust") {
            return self.fail(pos, Code::DuplicateField, clash);
        }
        fields
            .iter()
            .map(|f| {
                let rs = self.lower(&f.ty, &at.inside(NAMING.field(&f.key, &at.hint)))?;
                Ok(FieldRs {
                    name: field_ident(&f.key),
                    key: f.key.clone(),
                    optional: f.optional,
                    rs,
                    deprecated: deprecated([f.attrs.as_slice()]),
                })
            })
            .collect()
    }

    fn payload(&mut self, case: &'a Case, at: &At<'a>) -> Result<Payload<'a>, Error> {
        let place = format!("tag {} of {}", case.tag, at.hint);
        let n = case.payload.len();
        let inside = |i: usize| at.inside(NAMING.payload(&case.tag, i, n, &at.hint));
        Ok(match case.payload.as_slice() {
            [] => Payload::None,
            [Ty::Record { closed, fields, .. }] if fields.len() <= WIDE => {
                Payload::Record { closed: *closed, fields, rs: self.fields(fields, &inside(0), &place)? }
            }
            [one] => {
                let Input { imports, own, .. } = self.input;
                let shape =
                    |name: &str| own.get(name).map(|o| &o.shape).or(imports.get(name).map(|i| &i.shape)).cloned();
                match crate::graph::record_case(one, shape) {
                    Some(reserved) => {
                        let shown = match one {
                            Ty::Record { fields, .. } => record_shown(fields, imports),
                            _ => written(one, imports),
                        };
                        Payload::Named { rs: Box::new(self.lower(one, &inside(0))?), shown, reserved }
                    }
                    None => Payload::Tuple(vec![self.lower(one, &inside(0))?]),
                }
            }
            items => Payload::Tuple(
                items.iter().enumerate().map(|(i, t)| self.lower(t, &inside(i))).collect::<Result<_, _>>()?,
            ),
        })
    }

    /// `{ … }`: a struct.
    fn record(&mut self, item: &Item<'a>, closed: bool, fields: &'a [Field]) -> Result<TokenStream, Error> {
        let fs = self.fields(fields, &item.at, &item.at.hint)?;
        let (name, g, label) = (&item.name, item.generics(), item.name.to_string());
        let decls = fs.iter().map(|f| f.decl(quote!(pub)));
        let entries = fs.iter().map(|f| {
            let n = &f.name;
            f.en(quote!(self.#n), false)
        });
        let bind = bind_record(quote!(::haus::de::Record::new(v, __d, #label)), closed, fields);
        let json_bind = bind_record(quote!(::haus::json::de::Object::new(j, __d, #label)), closed, fields);
        let written = fs.iter().map(|f| {
            let n = &f.name;
            f.write_json(quote!(self.#n), false)
        });
        let [decode, decode_value, from, from_value] = Reading::bodies(|reading| {
            let bind = if reading.json { &json_bind } else { &bind };
            let read = reading.fields(&fs, quote!(Self), |fields| quote!(::haus::de::record_value(__d, #fields)));
            quote! { #bind #read }
        });
        Ok(item.implement(
            item.header(&[]),
            quote!(pub struct #name #g { #(#decls),* }),
            Bodies {
                decode,
                decode_value,
                encode: quote!(::haus::ser::record(__e, |__e| [#(#entries),*])),
                from,
                from_value,
                to: quote!(::haus::json::ser::object(__e, |__e| [#(#written),*])),
                nullable: None,
            },
        ))
    }

    /// An alias that refers to itself: a struct around the aliased type.
    fn newtype(&mut self, item: &Item<'a>, ty: &'a Ty) -> Result<TokenStream, Error> {
        let inner = self.lower(ty, &item.at)?;
        // Its JSON can be null only through a `Maybe` that doesn't reach itself.
        let mut body = ty;
        while let Ty::Name { name, args, .. } = body
            && name == "Secret"
        {
            body = &args[0];
        }
        let nullable = match body {
            Ty::Name { name, pos, .. } if name == "Maybe" && self.tagged_maybes.contains(pos) => None,
            _ => Some((inner.nullable("FromJson"), inner.nullable("ToJson"))),
        };
        Ok(self.wrapper(item, inner, nullable))
    }

    /// `pub struct Name(pub T)`, decoded and encoded as `inner` is.
    fn wrapper(&self, item: &Item<'a>, inner: Rs, nullable: Option<(TokenStream, TokenStream)>) -> TokenStream {
        let (name, g, inner_ty) = (&item.name, item.generics(), &inner.ty);
        let [decode, decode_value, from, from_value] = Reading::bodies(|reading| {
            let read = reading.of(&inner).call(if reading.json { quote!(j) } else { quote!(v) });
            match reading.seen {
                false => quote!(#read.map(Self)),
                true => quote!(#read.map(|(x, value)| (Self(x), value))),
            }
        });
        item.implement(
            item.header(&[]),
            quote!(pub struct #name #g (pub #inner_ty);),
            Bodies {
                decode,
                decode_value,
                encode: inner.en.encode(quote!(&self.0)),
                from,
                from_value,
                to: inner.to_json.encode(quote!(&self.0)),
                nullable,
            },
        )
    }

    /// The error for `tag`, which none of `cases` has: it shows the tag,
    /// unless a case has a secret in it.
    fn unknown_tag(&self, cases: &[Case]) -> TokenStream {
        let Input { own, imports, .. } = self.input;
        let secret =
            |name: &str| own.get(name).map(|o| o.secret).or(imports.get(name).map(|i| i.secret)).unwrap_or_default();
        let tags = cases.iter().map(|c| &c.tag);
        match cases.iter().flat_map(|c| &c.payload).any(|t| can_hold_secret(t, &secret)) {
            true => quote!(::haus::de::hidden_tag(&[#(#tags),*])),
            false => quote!(::haus::de::unknown_tag(tag, &[#(#tags),*])),
        }
    }

    /// `closed < Tag … >`: a struct, checked for its tag.
    fn single(&mut self, item: &Item<'a>, case: &'a Case) -> Result<TokenStream, Error> {
        let (name, g, label, tag) = (&item.name, item.generics(), item.name.to_string(), &case.tag);
        // Checks the tag a value, a JSON object or a string holds.
        let unknown_tag = self.unknown_tag(std::slice::from_ref(case));
        let check = quote! {
            if tag != #tag {
                return ::std::result::Result::Err(#unknown_tag);
            }
        };
        let variant = quote!(let (tag, args, __d) = ::haus::de::variant(v, __d, #label)?; #check);
        let tagged = quote!(let (tag, r) = ::haus::json::de::variant(j, __d, #label)?; #check);
        // The bodies of the decoders: after the tag, `haus` reads the payload
        // and `json` reads it from the tag's object.
        let bodies = |haus: &dyn Fn(Reading) -> TokenStream, json: &dyn Fn(Reading) -> TokenStream| {
            Reading::bodies(|reading| match reading.json {
                false => {
                    let read = haus(reading);
                    quote! { #variant #read }
                }
                true => {
                    let read = json(reading);
                    quote! { #tagged #read }
                }
            })
        };
        let (definition, [decode, decode_value, from, from_value], encode, to) = match self.payload(case, &item.at)? {
            Payload::None => (
                quote!(pub struct #name;),
                Reading::bodies(|reading| {
                    let made = reading.bare(quote!(Self), tag);
                    match reading.json {
                        false => quote! { #variant ::haus::de::args::<0>(tag, args)?; #made },
                        // A closed variant whose tags have no payload: a string.
                        true => quote! { let tag = ::haus::json::de::tag_name(j, __d, #label)?; #check #made },
                    }
                }),
                quote!(__e.tag(#tag)),
                quote!(::haus::json::ser::tag_name(#tag, __e)),
            ),
            Payload::Tuple(items) => {
                let tys = items.iter().map(|r| &r.ty);
                let (bind, json_bind) =
                    (tuple_bind(&items, &case.payload, self.input.imports), tuple_json_bind(items.len()));
                let vars = vars(items.len());
                let encoded = tuple_en(&items);
                let written = tuple_to_json(&items);
                let read = |reading: Reading| reading.values(&reading.args(&items), quote!(Self), tag);
                (
                    quote!(pub struct #name #g (#(pub #tys),*);),
                    bodies(
                        &|reading| {
                            let read = read(reading);
                            quote! { #bind #read }
                        },
                        &|reading| {
                            let read = read(reading);
                            quote! { #json_bind #read }
                        },
                    ),
                    quote! {
                        let Self(#(#vars),*) = self;
                        ::haus::ser::tagged(#tag, __e, |__e| [#(#encoded),*])
                    },
                    quote! {
                        let Self(#(#vars),*) = self;
                        ::haus::json::ser::tagged(#tag, __e, |__e| [#(#written),*])
                    },
                )
            }
            Payload::Named { rs, shown, reserved } => {
                let ty = &rs.ty;
                let (encoded, written) = (rs.en.encode(quote!(a0)), rs.to_json.encode(quote!(a0)));
                let read = |reading: Reading| reading.values(&[reading.record_arg(&rs, &shown)], quote!(Self), tag);
                let (json, to) = match &reserved {
                    Some(field) => (
                        quote!(::std::result::Result::Err(::haus::json::de::no_json_form(#tag, #field))),
                        quote!(::haus::json::ser::no_json_form(#tag, #field)),
                    ),
                    None => (
                        quote!(),
                        quote! {
                            let Self(a0) = self;
                            ::haus::json::ser::record_case(#tag, __e, #written)
                        },
                    ),
                };
                (
                    quote!(pub struct #name #g (pub #ty);),
                    bodies(&read, &|reading| match reserved {
                        Some(_) => json.clone(),
                        None => read(reading),
                    }),
                    quote! {
                        let Self(a0) = self;
                        ::haus::ser::tagged(#tag, __e, |__e| [#encoded])
                    },
                    to,
                )
            }
            Payload::Record { closed, fields, rs } => {
                let decls = rs.iter().map(|f| f.decl(quote!(pub)));
                let entries = rs.iter().map(|f| {
                    let n = &f.name;
                    f.en(quote!(self.#n), false)
                });
                let bind = bind_record(record_payload(fields, self.input.imports), closed, fields);
                let json_bind = bind_payload(closed, fields);
                let reserved = reserved_field(fields);
                let read = |reading: Reading| {
                    reading.fields(
                        &rs,
                        quote!(Self),
                        |fields| quote!(::haus::de::tagged_record_value(#tag, __d, #fields)),
                    )
                };
                let to = match reserved {
                    Some(field) => quote!(::haus::json::ser::no_json_form(#tag, #field)),
                    None => {
                        let written = rs.iter().map(|f| {
                            let n = &f.name;
                            f.write_json(quote!(self.#n), false)
                        });
                        quote!(::haus::json::ser::tagged_object(#tag, __e, |__e| [#(#written),*]))
                    }
                };
                (
                    quote!(pub struct #name #g { #(#decls),* }),
                    bodies(
                        &|reading| {
                            let read = read(reading);
                            quote! { #bind #read }
                        },
                        &|reading| match reserved {
                            Some(field) => {
                                quote!(::std::result::Result::Err(::haus::json::de::no_json_form(#tag, #field)))
                            }
                            None => {
                                let read = read(reading);
                                quote! { #json_bind #read }
                            }
                        },
                    ),
                    quote!(::haus::ser::tagged_record(#tag, __e, |__e| [#(#entries),*])),
                    to,
                )
            }
        };
        Ok(item.implement(
            item.header(&case.attrs),
            definition,
            Bodies { decode, decode_value, encode, from, from_value, to, nullable: None },
        ))
    }

    /// `< A | B T | C { … } >`: an enum, with `Unknown` for other tags if it's
    /// open. With `id`, it has the constant `ID` (a type defined by name).
    fn variant(&mut self, item: &Item<'a>, closed: bool, cases: &'a [Case], id: bool) -> Result<TokenStream, Error> {
        let (name, g, label) = (&item.name, item.generics(), item.name.to_string());
        // Tags are the variants' names unchanged: the first that Rust can't
        // take, or that would take a name the enum has already.
        let clash = cases.iter().find_map(|case| {
            let tag = &case.tag;
            let reason = match tag.as_str() {
                "Unknown" if !closed => {
                    "an open variant can't have a tag Unknown in Rust (unknown tags decode to Unknown); close it"
                        .to_owned()
                }
                // A variant hides an associated item: `Answer::ID` would be the variant.
                "ID" if id => format!(
                    "in {label}, the tag `ID` can't be a Rust enum variant: it would hide `{label}::ID`, the type's id"
                ),
                // Of the names a tag can be (`[A-Z][A-Za-z0-9_]*`), Rust
                // reserves `Self`, which can't be a raw identifier either.
                _ if reserved(tag) => format!(
                    "in {}, the tag `{tag}` can't be a Rust enum variant: `{tag}` is reserved in Rust",
                    item.at.hint
                ),
                _ => return None,
            };
            Some((case.pos, reason))
        });
        if let Some((pos, reason)) = clash {
            return self.fail(pos, Code::DuplicateTag, reason);
        }
        // A closed variant whose tags have no payload is a string in JSON.
        let names_only = closed && cases.iter().all(|c| c.payload.is_empty());
        let arms = cases
            .iter()
            .map(|case| {
                let (tag, v) = (&case.tag, format_ident!("{}", case.tag));
                let deprecated = deprecated([case.attrs.as_slice()]);
                Ok(match self.payload(case, &item.at)? {
                    Payload::None => Arm {
                        decl: quote!(#deprecated #v),
                        reads: Reading::bodies(|reading| {
                            let made = reading.bare(quote!(Self::#v), tag);
                            match (reading.json, names_only) {
                                (false, _) => quote!(#tag => { ::haus::de::args::<0>(tag, args)?; #made }),
                                (true, true) => quote!(#tag => #made,),
                                (true, false) => quote!(#tag => { r.args::<0>()?; #made }),
                            }
                        }),
                        en: quote!(Self::#v => __e.tag(#tag)),
                        to_json: match names_only {
                            true => quote!(Self::#v => ::haus::json::ser::tag_name(#tag, __e)),
                            false => quote!(Self::#v => ::haus::json::ser::tagged(#tag, __e, |_| [])),
                        },
                    },
                    Payload::Tuple(items) => {
                        let tys = items.iter().map(|r| &r.ty);
                        let (bind, json_bind) = (tuple_bind(&items, &case.payload, self.input.imports), tuple_json_bind(items.len()));
                        let vars = vars(items.len());
                        let encoded = tuple_en(&items);
                        let written = tuple_to_json(&items);
                        Arm {
                            decl: quote!(#deprecated #v(#(#tys),*)),
                            reads: Reading::bodies(|reading| {
                                let read = reading.values(&reading.args(&items), quote!(Self::#v), tag);
                                let bind = if reading.json { &json_bind } else { &bind };
                                quote!(#tag => { #bind #read })
                            }),
                            en: quote!(Self::#v(#(#vars),*) => ::haus::ser::tagged(#tag, __e, |__e| [#(#encoded),*])),
                            to_json: quote!(Self::#v(#(#vars),*) => ::haus::json::ser::tagged(#tag, __e, |__e| [#(#written),*])),
                        }
                    }
                    Payload::Named { rs, shown, reserved } => {
                        let ty = &rs.ty;
                        let (encoded, written) = (rs.en.encode(quote!(a0)), rs.to_json.encode(quote!(a0)));
                        Arm {
                            decl: quote!(#deprecated #v(#ty)),
                            reads: Reading::bodies(|reading| match (reading.json, &reserved) {
                                (true, Some(field)) => {
                                    quote!(#tag => ::std::result::Result::Err(::haus::json::de::no_json_form(#tag, #field)),)
                                }
                                _ => {
                                    let read = reading.values(&[reading.record_arg(&rs, &shown)], quote!(Self::#v), tag);
                                    quote!(#tag => #read,)
                                }
                            }),
                            en: quote!(Self::#v(a0) => ::haus::ser::tagged(#tag, __e, |__e| [#encoded])),
                            to_json: match &reserved {
                                Some(field) => quote!(Self::#v(_) => ::haus::json::ser::no_json_form(#tag, #field)),
                                None => quote!(Self::#v(a0) => ::haus::json::ser::record_case(#tag, __e, #written)),
                            },
                        }
                    }
                    Payload::Record { closed, fields, rs } => {
                        let decls = rs.iter().map(|f| f.decl(quote!()));
                        let names: Vec<_> = rs.iter().map(|f| &f.name).collect();
                        let entries = rs.iter().map(|f| {
                            let n = &f.name;
                            f.en(quote!(#n), true)
                        });
                        let bind = bind_record(record_payload(fields, self.input.imports), closed, fields);
                        let json_bind = bind_payload(closed, fields);
                        let reserved = reserved_field(fields);
                        Arm {
                            decl: quote!(#deprecated #v { #(#decls),* }),
                            reads: Reading::bodies(|reading| match (reading.json, reserved) {
                                (true, Some(field)) => {
                                    quote!(#tag => ::std::result::Result::Err(::haus::json::de::no_json_form(#tag, #field)),)
                                }
                                _ => {
                                    let bind = if reading.json { &json_bind } else { &bind };
                                    let read = reading.fields(&rs, quote!(Self::#v), |fields| {
                                        quote!(::haus::de::tagged_record_value(#tag, __d, #fields))
                                    });
                                    quote!(#tag => { #bind #read })
                                }
                            }),
                            en: quote!(Self::#v { #(#names),* } => ::haus::ser::tagged_record(#tag, __e, |__e| [#(#entries),*])),
                            to_json: match reserved {
                                Some(field) => quote!(Self::#v { .. } => ::haus::json::ser::no_json_form(#tag, #field)),
                                None => {
                                    let written = rs.iter().map(|f| {
                                        let n = &f.name;
                                        f.write_json(quote!(#n), true)
                                    });
                                    quote!(Self::#v { #(#names),* } => ::haus::json::ser::tagged_object(#tag, __e, |__e| [#(#written),*]))
                                }
                            },
                        }
                    }
                })
            })
            .collect::<Result<Vec<_>, Error>>()?;
        let decls = arms.iter().map(|a| &a.decl);
        let (encode, to_json) = (arms.iter().map(|a| &a.en), arms.iter().map(|a| &a.to_json));
        let unknown_tag = self.unknown_tag(cases);
        let (other_decl, other_en, other_to_json) = match closed {
            true => (quote!(), quote!(), quote!()),
            false => (
                quote! {
                    /// A tag this schema doesn't list, kept as it was.
                    Unknown(::haus::Unknown),
                },
                quote!(Self::Unknown(u) => ::haus::Encode::encode_with(u, __e),),
                quote!(Self::Unknown(u) => ::haus::json::ser::unknown(u, __e),),
            ),
        };
        // The tag, from the value, or from the JSON: a string, or an object's `"_tag"`.
        let read_tag = |reading: Reading| match (reading.json, names_only) {
            (false, _) => quote!(let (tag, args, __d) = ::haus::de::variant(v, __d, #label)?;),
            (true, true) => quote!(let tag = ::haus::json::de::tag_name(j, __d, #label)?;),
            (true, false) => quote!(let (tag, r) = ::haus::json::de::variant(j, __d, #label)?;),
        };
        if closed && arms.is_empty() {
            // A closed variant without tags (`closed < ...NoTags >`, spec
            // §14): a type with no values, which decoding never makes.
            let [decode, decode_value, from, from_value] = Reading::bodies(|reading| {
                let read = match (reading.json, names_only) {
                    (false, _) => quote!(let (tag, _, _) = ::haus::de::variant(v, __d, #label)?;),
                    (true, true) => read_tag(reading),
                    (true, false) => quote!(let (tag, _) = ::haus::json::de::variant(j, __d, #label)?;),
                };
                quote! { #read ::std::result::Result::Err(#unknown_tag) }
            });
            return Ok(item.implement(
                item.header(&[]),
                quote!(pub enum #name #g {}),
                Bodies {
                    decode,
                    decode_value,
                    encode: quote!(match *self {}),
                    from,
                    from_value,
                    to: quote!(match *self {}),
                    nullable: None,
                },
            ));
        }
        let [decode, decode_value, from, from_value] = Reading::bodies(|reading| {
            let i = usize::from(reading.json) * 2 + usize::from(reading.seen);
            let (read_tag, reads) = (read_tag(reading), arms.iter().map(|a| &a.reads[i]));
            // An unknown tag is at the variant (spec §15), in JSON too.
            let other = match closed {
                true => quote!(_ => ::std::result::Result::Err(#unknown_tag)),
                false => {
                    let kept = reading.unknown();
                    quote!(_ => #kept)
                }
            };
            quote! {
                #read_tag
                match tag {
                    #(#reads)*
                    #other
                }
            }
        });
        Ok(item.implement(
            item.header(&[]),
            quote!(pub enum #name #g { #(#decls,)* #other_decl }),
            Bodies {
                decode,
                decode_value,
                encode: quote! {
                    match self {
                        #(#encode,)*
                        #other_en
                    }
                },
                from,
                from_value,
                to: quote! {
                    match self {
                        #(#to_json,)*
                        #other_to_json
                    }
                },
                nullable: None,
            },
        ))
    }
}

/// A case of an enum: its declaration, its arms in the decoders' bodies
/// (as [`Reading::bodies`] makes them), and in `encode` and `to_json`.
struct Arm {
    decl: TokenStream,
    reads: [TokenStream; 4],
    en: TokenStream,
    to_json: TokenStream,
}

// ── helpers ──────────────────────────────────────────────────

/// `ty` as the schema writes it, for messages and hints (see [`crate::graph::written`]).
fn written(ty: &Ty, imports: &HashMap<String, Imported>) -> String {
    crate::graph::written(ty, &|name| imports.get(name)?.inline.clone())
}

/// `a0, a1, …`: the payload values, bound by a pattern.
fn vars(n: usize) -> Vec<Ident> {
    numbered("a", n)
}

/// `prefix0, prefix1, …`.
fn numbered(prefix: &str, n: usize) -> Vec<Ident> {
    (0..n).map(|i| format_ident!("{prefix}{i}")).collect()
}

/// `let [a0, a1] = typed_args::<2>(tag, args, &["Float64", "Float64"])?;`:
/// the payload values of a case with `items`, whose types `types` the hint names.
fn tuple_bind(items: &[Rs], types: &[Ty], imports: &HashMap<String, Imported>) -> TokenStream {
    let (vars, n) = (vars(items.len()), Literal::usize_unsuffixed(items.len()));
    let types = types.iter().map(|t| written(t, imports));
    quote!(let [#(#vars),*] = ::haus::de::typed_args::<#n>(tag, args, &[#(#types),*])?;)
}

/// `record_payload(tag, args, "{ r: Float64 }")`: the record payload of a
/// case, with its type as the schema writes it for the hint.
fn record_payload(fields: &[Field], imports: &HashMap<String, Imported>) -> TokenStream {
    let record = record_shown(fields, imports);
    quote!(::haus::de::record_payload(tag, args, __d, #record))
}

/// `{ r: Float64 }`: a record type with `fields`, the first few of them.
fn record_shown(fields: &[Field], imports: &HashMap<String, Imported>) -> String {
    let shown: Vec<String> = fields
        .iter()
        .take(6)
        .map(|f| {
            let word = f.key.chars().next().is_some_and(|c| c.is_ascii_lowercase() || c == '_')
                && f.key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
            let key = if word { f.key.clone() } else { format!("{:?}", f.key) };
            format!("{key}{}: {}", if f.optional { "?" } else { "" }, written(&f.ty, imports))
        })
        .collect();
    let more = if fields.len() > 6 { ", …" } else { "" };
    match shown.is_empty() {
        true => "{}".to_owned(),
        false => format!("{{ {}{more} }}", shown.join(", ")),
    }
}

/// The encoded payload values `a0`, `a1`, ….
fn tuple_en(items: &[Rs]) -> Vec<TokenStream> {
    items.iter().zip(vars(items.len())).map(|(r, var)| r.en.encode(quote!(#var))).collect()
}

/// `let [a0, a1] = r.args::<2>()?;` (`r` a tag's JSON object), with `__d`
/// inside the payload: the payload values of a case with `n`.
fn tuple_json_bind(n: usize) -> TokenStream {
    let vars = vars(n);
    let n = Literal::usize_unsuffixed(n);
    quote!(let [#(#vars),*] = r.args::<#n>()?; let __d = r.payload(#n)?;)
}

/// The payload values `a0`, `a1`, … as JSON.
fn tuple_to_json(items: &[Rs]) -> Vec<TokenStream> {
    items.iter().zip(vars(items.len())).map(|(r, var)| r.to_json.encode(quote!(#var))).collect()
}

/// The first field of a record payload named `_tag` or `_args`: the case
/// has no schema-based JSON form (spec §16.3).
fn reserved_field(fields: &[Field]) -> Option<&str> {
    fields.iter().map(|f| f.key.as_str()).find(|k| matches!(*k, "_tag" | "_args"))
}

/// `r.closed(&["_tag", "a"])?;` for a closed record payload in JSON (`r` the tag's object).
fn bind_payload(closed: bool, fields: &[Field]) -> TokenStream {
    let keys = fields.iter().map(|f| &f.key);
    match closed {
        true => quote! { r.closed(&[#(#keys),*])?; },
        false => quote!(),
    }
}

/// `let r = <record>?;`, then `r.closed(&["a", "b"])?;` for a closed record.
/// An open record without fields only has to be a record: `<record>?;`.
fn bind_record(record: TokenStream, closed: bool, fields: &[Field]) -> TokenStream {
    let keys = fields.iter().map(|f| &f.key);
    match (closed, fields.is_empty()) {
        (true, _) => quote! { let r = #record?; r.closed(&[#(#keys),*])?; },
        (false, true) => quote! { #record?; },
        (false, false) => quote! { let r = #record?; },
    }
}

/// A line of a schema's comment for rustdoc, which reads Markdown: brackets,
/// `<` and addresses as they are, not as links and tags. Code in backticks
/// is left alone.
fn plain_text(line: &str) -> String {
    let parts = line.split('`').enumerate().map(|(i, part)| match i % 2 {
        0 => part.replace('[', "\\[").replace(']', "\\]").replace('<', "\\<").replace("://", "\\://"),
        _ => part.to_owned(),
    });
    parts.collect::<Vec<_>>().join("`")
}

/// `///` lines.
fn docs<'s>(lines: impl Iterator<Item = &'s str>) -> TokenStream {
    let lines = lines.map(|l| if l.is_empty() { String::new() } else { format!(" {l}") });
    quote!(#(#[doc = #lines])*)
}

/// `#[deprecated(note = "…")]` if any of the attribute lists say so (spec
/// §14), or nothing. Their messages are joined: Rust allows one `#[deprecated]`.
fn deprecated<'a>(lists: impl IntoIterator<Item = &'a [Attribute]>) -> TokenStream {
    let deprecations: Vec<Option<&str>> = lists.into_iter().filter_map(deprecation).collect();
    if deprecations.is_empty() {
        return quote!();
    }
    let mut notes: Vec<&str> = deprecations.into_iter().flatten().collect();
    notes.dedup();
    match notes.join("; ") {
        note if note.is_empty() => quote!(#[deprecated]),
        note => quote!(#[deprecated(note = #note)]),
    }
}

/// The parameters that each type uses, as Rust counts it: `a` isn't used in
/// `type T a = Maybe (T a)`, nor by a name given it that doesn't use it.
fn used_params<'a>(defs: &HashMap<&'a str, &'a TypeDef>) -> HashMap<&'a str, HashSet<&'a str>> {
    type Used<'a> = HashMap<&'a str, HashSet<&'a str>>;
    fn visit<'a>(ty: &'a Ty, defs: &HashMap<&'a str, &'a TypeDef>, used: &Used<'a>, out: &mut HashSet<&'a str>) {
        match ty {
            Ty::Param { name, .. } => {
                out.insert(name);
            }
            Ty::Name { name, args, .. } => match defs.get(name.as_str()) {
                Some(def) => {
                    let taken = |p: &String| used[name.as_str()].contains(p.as_str());
                    args.iter().zip(&def.params).filter(|(_, p)| taken(p)).for_each(|(a, _)| visit(a, defs, used, out));
                }
                None => args.iter().for_each(|a| visit(a, defs, used, out)),
            },
            Ty::Record { fields, .. } => fields.iter().for_each(|f| visit(&f.ty, defs, used, out)),
            Ty::Variant { cases, .. } => {
                cases.iter().flat_map(|c| &c.payload).for_each(|t| visit(t, defs, used, out));
            }
        }
    }
    fn names<'a>(ty: &'a Ty, out: &mut Vec<&'a str>) {
        match ty {
            Ty::Param { .. } => {}
            Ty::Name { name, args, .. } => {
                if !args.is_empty() {
                    out.push(name);
                }
                args.iter().for_each(|a| names(a, out));
            }
            Ty::Record { fields, .. } => fields.iter().for_each(|f| names(&f.ty, out)),
            Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).for_each(|t| names(t, out)),
        }
    }
    let mut users: HashMap<&str, Vec<&'a TypeDef>> = HashMap::new();
    for def in defs.values() {
        let mut given = vec![];
        names(&def.ty, &mut given);
        given.into_iter().for_each(|name| users.entry(name).or_default().push(def));
    }
    let mut used: Used<'a> = defs.keys().map(|name| (*name, HashSet::new())).collect();
    // One more look at a type each time that one it names turns out to use another parameter.
    let mut waiting: Vec<&TypeDef> = defs.values().copied().filter(|d| !d.params.is_empty()).collect();
    while let Some(def) = waiting.pop() {
        let mut now = HashSet::new();
        visit(&def.ty, defs, &used, &mut now);
        let before = used.get_mut(def.name.as_str()).expect("every type has an entry");
        if now.len() > before.len() {
            *before = now;
            let again = users.get(def.name.as_str()).into_iter().flatten().filter(|d| !d.params.is_empty());
            waiting.extend(again);
        }
    }
    used
}

/// The parameters a type expression names.
pub(crate) fn params_in<'a>(ty: &'a Ty, out: &mut HashSet<&'a str>) {
    match ty {
        Ty::Param { name, .. } => {
            out.insert(name);
        }
        Ty::Name { args, .. } => args.iter().for_each(|a| params_in(a, out)),
        Ty::Record { fields, .. } => fields.iter().for_each(|f| params_in(&f.ty, out)),
        Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).for_each(|t| params_in(t, out)),
    }
}

/// Whether Rust reserves `name`, a schema's type name, tag or parameter in
/// Pascal case, so that it can't be an identifier. Of the capitalised names
/// that is only `Self`, which can't be a raw identifier either.
fn reserved(name: &str) -> bool {
    syn::parse_str::<Ident>(name).is_err()
}

/// A type parameter: `a` → `A`, `elem` → `Elem`.
fn param(p: &str) -> Ident {
    format_ident!("{}", pascal(p))
}

/// `deliverTo` → `DeliverTo`, `pt-BR` → `PtBR`.
fn pascal(s: &str) -> String {
    s.split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(|w| w[..1].to_ascii_uppercase() + &w[1..])
        .collect()
}

/// Keywords a field can't be called (`r#type` instead).
const KEYWORDS: &[&str] = &[
    "as", "async", "await", "break", "const", "continue", "dyn", "else", "enum", "extern", "false", "fn", "for", "gen",
    "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "static", "struct",
    "trait", "true", "type", "unsafe", "use", "where", "while", "abstract", "become", "box", "do", "final", "macro",
    "override", "priv", "try", "typeof", "unsized", "virtual", "yield",
];

/// A field name in Rust: `deliverTo` → `deliver_to`, `type` → `r#type`, `pt-BR` → `pt_b_r`, `+1` → `_1`.
fn field_ident(key: &str) -> Ident {
    let snake = key.chars().enumerate().fold(String::new(), |mut out, (i, c)| {
        match c {
            c if c.is_ascii_uppercase() => {
                if i > 0 && !out.ends_with('_') {
                    out.push('_');
                }
                out.push(c.to_ascii_lowercase());
            }
            c if c.is_ascii_alphanumeric() || c == '_' => out.push(c),
            _ if !out.ends_with('_') => out.push('_'),
            _ => {}
        }
        out
    });
    match snake.as_str() {
        "" => format_ident!("_field"),
        // These can't be raw identifiers.
        "self" | "super" | "crate" => format_ident!("{snake}_"),
        s if s.starts_with(|c: char| c.is_ascii_digit()) => format_ident!("_{s}"),
        s if KEYWORDS.contains(&s) => Ident::new_raw(s, Span::call_site()),
        s => format_ident!("{s}"),
    }
}

#[cfg(test)]
mod tests {
    /// An id with a line break stays in the comment that names it.
    #[test]
    fn the_header_is_one_line() {
        let code = super::print(quote::quote!(), "x\nfn injected() {}\r\u{2028}").unwrap();
        assert_eq!(code.lines().filter(|line| !line.is_empty()).count(), 1, "{code}");
        assert!(syn::parse_file(&code).unwrap().items.is_empty(), "{code}");
    }
}
