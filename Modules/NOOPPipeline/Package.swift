// swift-tools-version: 6.0
import PackageDescription

let components = ["NOOPBluetooth", "NOOPStorage", "NOOPLogic", "NOOPMetrics", "NOOPTraining"]
let package = Package(
    name: "NOOPPipeline",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPPipeline", targets: ["NOOPPipeline"])],
    dependencies: components.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPPipeline", dependencies: components.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPPipelineTests", dependencies: ["NOOPPipeline"])
    ]
)
