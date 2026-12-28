// swift-tools-version: 6.0
import PackageDescription

let components = ["NOOPPipeline", "NOOPStorage", "NOOPLogic", "NOOPMetrics", "NOOPTraining"]
let package = Package(
    name: "NOOPImport",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPImport", targets: ["NOOPImport"])],
    dependencies: components.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPImport", dependencies: components.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPImportTests", dependencies: ["NOOPImport"])
    ]
)
