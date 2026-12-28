// swift-tools-version: 6.0
import PackageDescription

let components = ["NOOPPipeline", "NOOPStorage", "NOOPLogic", "NOOPTraining", "NOOPMetrics"]
let package = Package(
    name: "NOOPCoach",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPCoach", targets: ["NOOPCoach"])],
    dependencies: components.map { .package(path: "../" + $0) },
    targets: [
        .target(name: "NOOPCoach", dependencies: components.map { .product(name: $0, package: $0) }
                + [.product(name: "NOOPVoice", package: "NOOPLogic")]),
        .testTarget(name: "NOOPCoachTests", dependencies: ["NOOPCoach"])
    ]
)
