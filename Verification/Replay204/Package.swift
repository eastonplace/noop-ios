// swift-tools-version: 6.0
import PackageDescription
let names = ["NOOPPipeline", "NOOPStorage", "NOOPLogic", "NOOPMetrics"]
let package = Package(name: "Replay204", platforms: [.macOS(.v14)],
    dependencies: names.map { .package(path: "../../Modules/" + $0) },
    targets: [.executableTarget(name: "Replay204", dependencies: names.map { .product(name: $0, package: $0) })])
