// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChameleonKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "ChameleonKit", targets: ["ChameleonKit"])],
    targets: [
        .target(name: "CMfcCrypto"),
        .target(name: "ChameleonKit", dependencies: ["CMfcCrypto"]),
        .testTarget(name: "ChameleonKitTests", dependencies: ["ChameleonKit"]),
    ]
)
