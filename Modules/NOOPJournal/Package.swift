// swift-tools-version: 6.0
import PackageDescription

let components = ["NOOPPipeline", "NOOPStorage", "NOOPLogic"]
let package = Package(
    name: "NOOPJournal",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPJournal", targets: ["NOOPJournal"])],
    dependencies: components.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPJournal", dependencies: components.map { .product(name: $0, package: $0) }
                + [.product(name: "NOOPVoice", package: "NOOPLogic")]),
        .testTarget(name: "NOOPJournalTests", dependencies: ["NOOPJournal"])
    ]
)
