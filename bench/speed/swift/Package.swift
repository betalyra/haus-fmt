// swift-tools-version: 6.0
// The Swift speed benchmark, haus against Foundation's JSONSerialization
// (../../README.md, "Speed (Swift)"): a package of its own, outside swift/.
import PackageDescription

let package = Package(
    name: "haus-bench-speed",
    platforms: [.macOS(.v13)],
    // The manifest at the root, as SwiftPM users take it: this directory has the name of
    // swift/, and SwiftPM tells packages apart by the names of their directories.
    dependencies: [.package(name: "Haus", path: "../../..")],
    targets: [
        .executableTarget(name: "haus-bench-speed", dependencies: [.product(name: "Haus", package: "Haus")])
    ]
)
