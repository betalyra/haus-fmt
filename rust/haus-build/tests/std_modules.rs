//! The standard modules' compiled rules in haus-fmt are generated from their
//! schemas (spec/std, the copies in haus-fmt-schema): haus/src/time_rules.rs
//! for std/time (its types are in haus/src/time.rs), and
//! haus/src/uuid_rules.rs for std/uuid (its type is in haus/src/uuid.rs). This
//! test checks that both are what haus-fmt-build generates now; with
//! `HAUS_WRITE_STD_MODULES=1` it writes them.

use std::path::Path;

/// Each generated file, and what it is generated from.
fn generated() -> [(&'static str, String); 2] {
    let text = |module: &str| haus_schema::std_module(module).expect("a standard module");
    [
        ("haus/src/time_rules.rs", haus_build::rules_module(text("std/time"), "std/time").expect("std/time")),
        ("haus/src/uuid_rules.rs", haus_build::rules_module(text("std/uuid"), "std/uuid").expect("std/uuid")),
    ]
}

#[test]
fn the_standard_modules_code_is_generated_from_their_schemas() {
    let rust = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let write = std::env::var_os("HAUS_WRITE_STD_MODULES").is_some();
    for (file, code) in generated() {
        let path = rust.join(file);
        match write {
            true => std::fs::write(&path, code).expect("written"),
            false => assert_eq!(
                std::fs::read_to_string(&path).expect("read"),
                code,
                "{file} is out of date: HAUS_WRITE_STD_MODULES=1 cargo test -p haus-fmt-build --test std_modules"
            ),
        }
    }
}

#[test]
fn haus_schema_has_the_standard_modules_of_the_spec() {
    let spec = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../spec/std");
    for (module, text) in haus_schema::STD_MODULES {
        let file = spec.join(format!("{}.schema.haus", module.trim_start_matches("std/")));
        assert_eq!(
            std::fs::read_to_string(&file).expect("read"),
            text,
            "{module}: copy {} to haus-schema/std",
            file.display()
        );
    }
}
