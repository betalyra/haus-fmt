fn main() -> Result<(), haus_build::Error> {
    // The package's types; their rules are in schema.haus, and the generated code checks them.
    haus_build::package()
}
