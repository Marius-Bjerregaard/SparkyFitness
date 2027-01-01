// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SparkyKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "SparkyKit", targets: ["SparkyKit"])],
    targets: [
        .target(
            name: "SparkyKit",
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]),
        .testTarget(name: "SparkyKitTests", dependencies: ["SparkyKit"]),
    ]
)
