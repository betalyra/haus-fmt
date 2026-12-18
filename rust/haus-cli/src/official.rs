//! The official packages, built in (packages.md §2, "Tools"; §3): their
//! files, from their crates, their rules included (in their schemas). A
//! schema imports them by name, and nothing gives them; a package given with
//! one of their names must be byte for byte the built-in one.

use haus_schema::Package;

/// The official packages' files: manifest and schema.
const FILES: [(&str, &str); 3] = [
    (haus_money::MANIFEST, haus_money::SCHEMA),
    (haus_geo::MANIFEST, haus_geo::SCHEMA),
    (haus_net::MANIFEST, haus_net::SCHEMA),
];

/// The official packages, as values.
pub(crate) fn packages() -> Vec<Package> {
    FILES
        .into_iter()
        .map(|(manifest, schema)| Package::make(manifest, schema).expect("an official package is valid"))
        .collect()
}

#[cfg(test)]
mod tests {
    /// The built-in texts are the files of extensions/, byte for byte.
    #[test]
    fn the_official_packages_are_the_files_of_extensions() {
        let extensions = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../extensions");
        for ((manifest, schema), dir) in super::FILES.into_iter().zip(["money", "geo", "net"]) {
            let read = |file: &str| std::fs::read_to_string(extensions.join(dir).join(file)).unwrap();
            assert_eq!((manifest, schema), (read("package.haus").as_str(), read("schema.haus").as_str()), "{dir}");
        }
    }
}
