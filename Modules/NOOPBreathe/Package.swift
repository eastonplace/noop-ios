// swift-tools-version: 6.0
import PackageDescription

let modules = ["NOOPLogic", "NOOPMetrics", "NOOPPipeline", "NOOPStorage"]
let package = Package(
    name: "NOOPBreathe",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPBreathe", targets: ["NOOPBreathe"])],
    dependencies: modules.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPBreathe", dependencies: modules.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPBreatheTests", dependencies: ["NOOPBreathe"])
    ]
)
