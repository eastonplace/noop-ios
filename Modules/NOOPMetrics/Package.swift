// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NOOPMetrics",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "NOOPMetrics", targets: ["NOOPMetrics"])],
    targets: [
        .target(name: "NOOPMetrics"),
        .testTarget(name: "NOOPMetricsTests", dependencies: ["NOOPMetrics"])
    ]
)
