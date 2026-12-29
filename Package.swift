// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "Ladle", platforms: [.macOS(.v15)],
    products: [.library(name: "SoupKit", targets: ["SoupKit"]), .executable(name: "soupctl", targets: ["soupctl"]), .executable(name: "Ladle", targets: ["Ladle"])],
    targets: [
        .target(name: "SoupKit"),
        .executableTarget(name: "soupctl", dependencies: ["SoupKit"]),
        .executableTarget(name: "Ladle", dependencies: ["SoupKit"]),
        .testTarget(name: "SoupKitTests", dependencies: ["SoupKit"]),
    ],
    swiftLanguageModes: [.v5])
