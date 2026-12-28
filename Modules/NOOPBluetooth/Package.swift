// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NOOPBluetooth",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NOOPBluetooth", targets: ["NOOPBluetooth"])],
    targets: [
        .target(name: "NOOPBluetooth"),
        .testTarget(name: "NOOPBluetoothTests", dependencies: ["NOOPBluetooth"])
    ]
)
