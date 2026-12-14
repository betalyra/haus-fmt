//! A codec for a type that can't have one is a mistake of the
//! configuration (packages.md §7, codecs.api.no-codec-types): no code.

use haus_build::{Codec, Packages};

#[test]
fn a_codec_for_a_type_that_cant_have_one_is_rejected() {
    let codec = |id: &str| Codec { id: id.into(), path: "crate::C".into() };
    let generate = |text: &str, id: &str| haus_build::generate(text, "app", &[codec(id)], &Packages::none());
    let e = generate("type Entry = { at: Int }\ntype Log = Stream Entry", "./app#Log").unwrap_err();
    assert_eq!((e.code(), e.reason().contains("Log is a Stream: set the codec for Entry")), (None, true), "{e}");
    let e = generate("type Pair a = { a: a }\ntype R = Pair Int", "./app#Pair").unwrap_err();
    assert_eq!((e.code(), e.reason().contains("Pair a has parameters")), (None, true), "{e}");
    let e = generate("type R = Maybe Int", "prelude#Maybe").unwrap_err();
    assert_eq!((e.code(), e.reason().contains("Maybe has 1 parameter")), (None, true), "{e}");
    // A type without parameters can have one.
    assert!(generate("type Entry = { at: Int }\ntype Log = Stream Entry", "./app#Entry").is_ok());
}
