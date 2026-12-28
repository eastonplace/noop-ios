// swift-tools-version: 6.0
import PackageDescription

let modules = ["NOOPLogic", "NOOPMetrics", "NOOPPipeline", "NOOPStorage"]
let package = Package(
    name: "NOOPInsights",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPInsights", targets: ["NOOPInsights"])],
    dependencies: modules.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPInsights", dependencies: modules.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPInsightsTests", dependencies: ["NOOPInsights"])
    ]
)
