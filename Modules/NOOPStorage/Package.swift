// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NOOPStorage",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPStorage", targets: ["NOOPStorage"])],
    targets: [
        .target(name: "NOOPStorage", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "NOOPStorageTests", dependencies: ["NOOPStorage"], resources: [.copy("Schema")])
    ]
)
