// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NOOPTraining",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPTraining", targets: ["NOOPTraining"])],
    dependencies: [.package(path: "../NOOPMetrics"), .package(path: "../NOOPLogic")],
    targets: [
        .target(name: "NOOPTraining", dependencies: ["NOOPMetrics", "NOOPLogic"], resources: [.copy("Resources/Moves"), .copy("Resources/library.json")]),
        .testTarget(name: "NOOPTrainingTests", dependencies: ["NOOPTraining"])
    ]
)
