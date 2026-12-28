// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NOOPLogic",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NOOPLogic", targets: ["NOOPLogic"]),
        .library(name: "NOOPVoice", targets: ["NOOPVoice"])
    ],
    targets: [
        .target(name: "NOOPLogic", resources: [.process("Resources/Activities.xcassets")]),
        .target(name: "NOOPVoice"),
        .testTarget(name: "NOOPLogicTests", dependencies: ["NOOPLogic", "NOOPVoice"])
    ]
)
