// swift-tools-version: 6.0
import PackageDescription

let modules = ["NOOPBluetooth", "NOOPLogic", "NOOPMetrics", "NOOPPipeline", "NOOPStorage"]
let package = Package(
    name: "NOOPDeviceTools",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPDeviceTools", targets: ["NOOPDeviceTools"])],
    dependencies: modules.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPDeviceTools", dependencies: modules.map { .product(name: $0, package: $0) }),
        .testTarget(name: "NOOPDeviceToolsTests", dependencies: ["NOOPDeviceTools"])
    ]
)
