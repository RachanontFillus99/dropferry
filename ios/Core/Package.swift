// swift-tools-version:5.9
import PackageDescription

// Everything here is plain Foundation, so it builds and is tested on Linux as well as in Xcode.
let package = Package(
    name: "PocketDropCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PocketDropCore", targets: ["PocketDropCore"])],
    targets: [
        .target(name: "PocketDropCore"),
        .testTarget(name: "PocketDropCoreTests", dependencies: ["PocketDropCore"]),
    ]
)
