// swift-tools-version: 6.0
import PackageDescription

let components = ["NOOPPipeline", "NOOPStorage", "NOOPTraining", "NOOPLogic", "NOOPMetrics"]
let package = Package(
    name: "NOOPHealth",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPHealth", targets: ["NOOPHealth"])],
    dependencies: components.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPHealth", dependencies: components.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPHealthTests", dependencies: ["NOOPHealth"])
    ]
)
